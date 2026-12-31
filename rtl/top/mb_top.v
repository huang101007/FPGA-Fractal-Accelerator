`timescale 1ns / 1ps
`default_nettype none

// 頂層只負責接線。單核測試將 NUM_CORES 設為 1，以 BRAM 接收結果。
module mb_top #(
    parameter integer NUM_CORES = 4,
    parameter integer CORE_W = 24,
    parameter integer FIFO_DEPTH = 64,
    parameter integer USE_DMA = 0
) (
    input wire clk,
    input wire rst_n,

    input wire [11:0] s_axi_awaddr,
    input wire [2:0] s_axi_awprot,
    input wire s_axi_awvalid,
    output wire s_axi_awready,
    input wire [31:0] s_axi_wdata,
    input wire [3:0] s_axi_wstrb,
    input wire s_axi_wvalid,
    output wire s_axi_wready,
    output wire [1:0] s_axi_bresp,
    output wire s_axi_bvalid,
    input wire s_axi_bready,

    input wire [11:0] s_axi_araddr,
    input wire [2:0] s_axi_arprot,
    input wire s_axi_arvalid,
    output wire s_axi_arready,
    output wire [31:0] s_axi_rdata,
    output wire [1:0] s_axi_rresp,
    output wire s_axi_rvalid,
    input wire s_axi_rready,

    output wire bram_en,
    output wire [3:0] bram_we,
    output wire [15:0] bram_addr,
    output wire [31:0] bram_wdata,

    output wire [63:0] m_axis_tdata,
    output wire [7:0] m_axis_tkeep,
    output wire m_axis_tlast,
    output wire m_axis_tvalid,
    input wire m_axis_tready
);
    // AXI 保留原始 Reset，才能回覆發出 SOFT_RESET 的那筆寫入。
    // 其餘七種模組共用 path_rst_n，避免只清掉部分資料路徑。
    wire start;
    wire soft_reset;
    wire path_rst_n = rst_n && !soft_reset;

    wire [15:0] width, height, max_iter;
    wire signed [23:0] x_min, y_min, x_step, y_step;
    wire dynamic_mode;
    wire [31:0] total_pixels;

    // render_ctrl 將執行狀態和計數送回 AXI，供 PS 讀取。
    wire busy, done, all_issued;
    wire [31:0] issued_pixels, completed_pixels;
    wire [63:0] cycle_count, sched_stalls, fifo_full_cycles, out_stalls;
    wire [64*NUM_CORES-1:0] core_work_cycles, core_wait_cycles;
    wire [32*NUM_CORES-1:0] core_jobs;

    // 資料向下游流動，Ready 由各段的接收者單獨驅動。
    wire                    task_valid;
    wire                    task_ready;  // Scheduler
    wire [            79:0] task_data;

    wire [   NUM_CORES-1:0] core_task_valid;
    wire [   NUM_CORES-1:0] core_task_ready;  // 各 Core 只驅動自己的 bit
    wire [80*NUM_CORES-1:0] core_task_data;
    wire [   NUM_CORES-1:0] core_computing;
    wire [   NUM_CORES-1:0] core_result_valid;
    wire [   NUM_CORES-1:0] core_result_ready;  // Arbiter
    wire [48*NUM_CORES-1:0] core_result_data;

    wire                    arb_valid;
    wire                    arb_ready;  // FIFO
    wire [            47:0] arb_data;
    wire                    fifo_full;
    wire                    head_valid;
    wire                    head_ready;  // Sink
    wire [            47:0] head_data;

    // BRAM 模式不接受外部 Stream 的背壓。
    wire                    stream_ready = USE_DMA ? m_axis_tready : 1'b0;

    // 1. PS 寫入設定，合法的 START 命令在寫入提交時產生一拍 start。
    axi_lite_regs #(
        .NUM_CORES(NUM_CORES),
        .CORE_W(CORE_W),
        .FIFO_DEPTH(FIFO_DEPTH),
        .USE_DMA(USE_DMA)
    ) regs (
        .clk(clk),
        .rst_n(rst_n),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awprot(s_axi_awprot),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arprot(s_axi_arprot),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .width(width),
        .height(height),
        .x_min(x_min),
        .y_min(y_min),
        .x_step(x_step),
        .y_step(y_step),
        .max_iter(max_iter),
        .dynamic_mode(dynamic_mode),
        .total_pixels(total_pixels),
        .start(start),
        .soft_reset(soft_reset),
        .busy(busy),
        .done(done),
        .all_issued(all_issued),
        .issued_pixels(issued_pixels),
        .completed_pixels(completed_pixels),
        .cycle_count(cycle_count),
        .sched_stalls(sched_stalls),
        .fifo_full_cycles(fifo_full_cycles),
        .out_stalls(out_stalls),
        .core_work_cycles(core_work_cycles),
        .core_wait_cycles(core_wait_cycles),
        .core_jobs(core_jobs)
    );

    // 2. 產生器每次交接一個 80-bit Task。Scheduler 決定由哪個 lane 接收。
    coord_gen coords (
        .clk(clk),
        .rst_n(path_rst_n),
        .start(start),
        .width(width),
        .height(height),
        .x_min(x_min),
        .y_min(y_min),
        .x_step(x_step),
        .y_step(y_step),
        .task_valid(task_valid),
        .task_ready(task_ready),
        .task_data(task_data)
    );

    task_scheduler #(
        .NUM_CORES(NUM_CORES)
    ) scheduler (
        .clk(clk),
        .rst_n(path_rst_n),
        .start(start),
        .dynamic_mode(dynamic_mode),
        .task_valid(task_valid),
        .task_ready(task_ready),
        .task_data(task_data),
        .core_task_valid(core_task_valid),
        .core_task_ready(core_task_ready),
        .core_task_data(core_task_data)
    );

    // 3. 只在此處切分 lane。單核時 i=0，Task 取 [79:0]，Result 寫入 [47:0]。
    genvar i;
    generate
        for (i = 0; i < NUM_CORES; i = i + 1) begin : lanes
            mandelbrot_core #(
                .CORE_W(CORE_W)
            ) core (
                .clk(clk),
                .rst_n(path_rst_n),
                .max_iter(max_iter),
                .task_valid(core_task_valid[i]),
                .task_ready(core_task_ready[i]),
                .task_data(core_task_data[80*i+:80]),
                .computing(core_computing[i]),
                .result_valid(core_result_valid[i]),
                .result_ready(core_result_ready[i]),
                .result_data(core_result_data[48*i+:48])
            );
        end
    endgenerate

    // 4. Arbiter 每拍最多送一筆 Result 進 FIFO。入隊後仍須等到 Sink 接收。
    result_arbiter #(
        .NUM_CORES(NUM_CORES)
    ) arbiter (
        .clk(clk),
        .rst_n(path_rst_n),
        .start(start),
        .core_result_valid(core_result_valid),
        .core_result_ready(core_result_ready),
        .core_result_data(core_result_data),
        .arb_valid(arb_valid),
        .arb_ready(arb_ready),
        .arb_data(arb_data)
    );

    result_fifo #(
        .FIFO_DEPTH(FIFO_DEPTH)
    ) fifo (
        .clk(clk),
        .rst_n(path_rst_n),
        .arb_valid(arb_valid),
        .arb_ready(arb_ready),
        .arb_data(arb_data),
        .head_valid(head_valid),
        .head_ready(head_ready),
        .head_data(head_data),
        .fifo_full(fifo_full)
    );

    // 5. BRAM 使用 word address，Sink 在 head_valid && head_ready 同拍寫入。
    result_sink #(
        .USE_DMA(USE_DMA)
    ) sink (
        .clk(clk),
        .rst_n(path_rst_n),
        .head_valid(head_valid),
        .head_ready(head_ready),
        .head_data(head_data),
        .total_pixels(total_pixels),
        .completed_pixels(completed_pixels),
        .bram_en(bram_en),
        .bram_we(bram_we),
        .bram_addr(bram_addr),
        .bram_wdata(bram_wdata),
        .m_axis_tdata(m_axis_tdata),
        .m_axis_tkeep(m_axis_tkeep),
        .m_axis_tlast(m_axis_tlast),
        .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(stream_ready)
    );

    // 6. 控制器只旁聽握手，最後一次寫入更新 completed_pixels 和 done，沒有額外延遲。
    render_ctrl #(
        .NUM_CORES(NUM_CORES)
    ) ctrl (
        .clk(clk),
        .rst_n(path_rst_n),
        .start(start),
        .total_pixels(total_pixels),
        .task_valid(task_valid),
        .task_ready(task_ready),
        .core_task_valid(core_task_valid),
        .core_task_ready(core_task_ready),
        .core_computing(core_computing),
        .core_result_valid(core_result_valid),
        .core_result_ready(core_result_ready),
        .fifo_full(fifo_full),
        .head_valid(head_valid),
        .head_ready(head_ready),
        .busy(busy),
        .done(done),
        .all_issued(all_issued),
        .issued_pixels(issued_pixels),
        .completed_pixels(completed_pixels),
        .cycle_count(cycle_count),
        .sched_stalls(sched_stalls),
        .fifo_full_cycles(fifo_full_cycles),
        .out_stalls(out_stalls),
        .core_work_cycles(core_work_cycles),
        .core_wait_cycles(core_wait_cycles),
        .core_jobs(core_jobs)
    );
endmodule

`default_nettype wire
