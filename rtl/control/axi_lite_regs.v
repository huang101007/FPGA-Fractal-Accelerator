`timescale 1ns / 1ps

// 讀取、寫入各自最多允許一筆未完成的交易
module axi_lite_regs #(
    parameter integer NUM_CORES = 4,
    parameter integer CORE_W = 24,
    parameter integer FIFO_DEPTH = 64,
    parameter integer USE_DMA = 0
) (
    input wire clk,
    rst_n,

    // AXI4-Lite：讀寫位址及保護屬性
    input wire [11:0] s_axi_awaddr,
    s_axi_araddr,
    input wire [ 2:0] s_axi_awprot,
    s_axi_arprot,

    // AXI4-Lite：Handshake 訊號
    input wire s_axi_awvalid,
    s_axi_wvalid,
    s_axi_bready,
    s_axi_arvalid,
    s_axi_rready,

    // 寫入資料及 Byte Enable
    input wire [31:0] s_axi_wdata,
    input wire [ 3:0] s_axi_wstrb,

    // AXI4-Lite：Ready 與 Response
    output wire s_axi_awready,
    s_axi_wready,
    s_axi_arready,
    output reg s_axi_bvalid,
    s_axi_rvalid,
    output reg [1:0] s_axi_bresp,
    s_axi_rresp,
    output reg [31:0] s_axi_rdata,

    // Mandelbrot 運算參數
    output reg [15:0] width,
    height,
    max_iter,
    output reg signed [23:0] x_min,
    y_min,
    x_step,
    y_step,
    output reg dynamic_mode,
    output wire [31:0] total_pixels,

    // 運算控制訊號
    output wire start,
    soft_reset,

    // 系統運算狀態
    input wire busy,
    done,
    all_issued,
    input wire [31:0] issued_pixels,
    completed_pixels,

    // 整體系統效能統計
    input wire [63:0] cycle_count,
    sched_stalls,
    fifo_full_cycles,
    out_stalls,

    // 各 Compute Core 的效能統計
    input wire [64*NUM_CORES-1:0] core_work_cycles,
    core_wait_cycles,
    input wire [32*NUM_CORES-1:0] core_jobs
);

    // AXI 回應代碼：成功 / Slave Error
    localparam [1:0] OKAY = 2'b00, SLVERR = 2'b10;

    // 將硬體規格封裝成一個 32-bit 暫存器
    localparam [31:0] INFO = {FIFO_DEPTH[14:0], USE_DMA[0], CORE_W[7:0], NUM_CORES[7:0]};

    // 寫入交易的暫存狀態
    reg active, have_aw, have_w;
    reg [11:0] addr;
    reg [31:0] data;
    reg [ 3:0] strb;

    // 尚未收到對應資訊，且沒有等待完成的寫入回應時，才接受資料
    assign s_axi_awready = active && !have_aw && !s_axi_bvalid;
    assign s_axi_wready  = active && !have_w && !s_axi_bvalid;
    assign s_axi_arready = active && !s_axi_rvalid;

    // 位址及資料皆已收到，才能正式執行寫入
    wire write_commit = have_aw && have_w;

    // 判斷是否為合法的 Configuration Register 位址
    wire cfg_addr = (addr[11:4] == 8'h01 || addr[11:4] == 8'h02) && addr[1:0] == 0;

    // 允許寫入設定暫存器或 CMD Register
    wire writable = cfg_addr || addr == 0;

    // 將 4-bit Byte Strobe 展開成 32-bit Mask
    wire [31:0] mask = {{8{strb[3]}}, {8{strb[2]}}, {8{strb[1]}}, {8{strb[0]}}};

    // 保留被選取的寫入資料
    wire [31:0] masked_data = data & mask;

    assign total_pixels = width * height;

    // decode only the buffered, strobed byte on the commit edge.
    wire [7:0] command = write_commit && addr == 0 ? masked_data[7:0] : 8'd0;
    localparam [7:0] CMD_START = 1, CMD_RESET = 2, CMD_CLEAR = 4;
    reg [7:0] error_code;
    wire cfg_effect = write_commit && cfg_addr &&
        ((addr == 12'h02c) ? strb[0] :
         (addr >= 12'h018 && addr <= 12'h024) ? |strb[2:0] : |strb[1:0]);

    // Signed Q4.20 endpoints. Widen the span and both operands before arithmetic.
    function axis_ok;
        input [15:0] length;
        input signed [23:0] origin, step;
        reg signed [39:0] first, delta, span, last;
        begin
            first = origin;
            delta = step;
            span = (length == 0) ? 40'sd0 : $signed({1'b0, length}) - 40'sd1;
            last = first + span * delta;
            axis_ok = first >= -40'sd3145728 && first <= 40'sd3145728 &&
                      last  >= -40'sd3145728 && last  <= 40'sd3145728;
        end
    endfunction

    wire size_ok = width != 0 && width <= 4096 && height != 0 && height <= 4096 &&
                   total_pixels <= 65536;
    wire coords_ok = axis_ok(width, x_min, x_step) && axis_ok(height, y_min, y_step);
    wire [7:0] config_error = !size_ok ? 8'd3 : max_iter == 0 ? 8'd4 : !coords_ok ? 8'd5 : 8'd0;

    // Sample pre-edge busy, including ET. No registered delay between commit and E0.
    assign start = rst_n && !busy && command == CMD_START && !error_code && !config_error;
    assign soft_reset = rst_n && !busy && command == CMD_RESET;

    always @(posedge clk) begin
        if (!rst_n || soft_reset || (!busy && command == CMD_CLEAR)) error_code <= 0;
        else if (error_code == 0) begin
            if (busy && (cfg_effect || command != 0)) error_code <= 1;
            else if (command == CMD_START) error_code <= config_error;
            else if (command != 0) error_code <= 2;
        end
    end

    // ==================== AXI Write Transaction ====================

    always @(posedge clk) begin
        if (!rst_n) begin
            active <= 0;
            have_aw <= 0;
            have_w <= 0;
            s_axi_bvalid <= 0;
            s_axi_bresp <= OKAY;
            addr <= 0;
            data <= 0;
            strb <= 0;
        end else begin
            active <= 1;

            // AW Channel：接收並保存寫入位址
            if (s_axi_awvalid && s_axi_awready) begin
                have_aw <= 1;
                addr <= s_axi_awaddr;
            end

            // W Channel：接收並保存寫入資料及 Byte Strobe
            if (s_axi_wvalid && s_axi_wready) begin
                have_w <= 1;
                data   <= s_axi_wdata;
                strb   <= s_axi_wstrb;
            end

            // 位址和資料皆已接收，完成寫入交易並產生回應
            if (write_commit) begin
                have_aw <= 0;
                have_w <= 0;
                s_axi_bvalid <= 1;
                s_axi_bresp <= writable ? OKAY : SLVERR;
            end else if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 0;
        end
    end

    // ==================== Configuration Registers ====================

    always @(posedge clk) begin
        if (!rst_n || soft_reset) begin
            width <= 0;
            height <= 0;
            x_min <= 0;
            y_min <= 0;
            x_step <= 0;
            y_step <= 0;
            max_iter <= 0;
            dynamic_mode <= 0;

            // 只有合法寫入且系統未運算時，才能修改參數
        end else if (write_commit && cfg_addr && !busy) begin
            case (addr)
                // 根據 Byte Strobe 更新指定的 Bytes
                12'h010: width <= (width & ~mask[15:0]) | masked_data[15:0];
                12'h014: height <= (height & ~mask[15:0]) | masked_data[15:0];
                12'h018: x_min <= (x_min & ~mask[23:0]) | masked_data[23:0];
                12'h01c: y_min <= (y_min & ~mask[23:0]) | masked_data[23:0];
                12'h020: x_step <= (x_step & ~mask[23:0]) | masked_data[23:0];
                12'h024: y_step <= (y_step & ~mask[23:0]) | masked_data[23:0];
                12'h028: max_iter <= (max_iter & ~mask[15:0]) | masked_data[15:0];

                // dynamic_mode 只有 1 bit，位於最低 Byte
                12'h02c: if (strb[0]) dynamic_mode <= data[0];
            endcase
        end
    end

    // ==================== Read Address Decoder ====================

    reg [31:0] read_data;
    reg [1:0] read_resp;
    integer i;

    // 根據讀取位址，即時選擇對應的暫存器資料
    always @* begin
        read_resp = OKAY;
        read_data = 0;

        case (s_axi_araddr)

            // 控制與狀態暫存器
            12'h000: read_data = 0;
            12'h004: read_data = {28'd0, |error_code, all_issued, done, busy};
            12'h008: read_data = {24'd0, error_code};
            12'h00c: read_data = INFO;

            // 運算設定暫存器
            12'h010: read_data = {16'd0, width};
            12'h014: read_data = {16'd0, height};
            12'h018: read_data = {8'd0, x_min};
            12'h01c: read_data = {8'd0, y_min};
            12'h020: read_data = {8'd0, x_step};
            12'h024: read_data = {8'd0, y_step};
            12'h028: read_data = {16'd0, max_iter};
            12'h02c: read_data = {31'd0, dynamic_mode};

            // 系統效能統計
            12'h030: read_data = issued_pixels;
            12'h034: read_data = completed_pixels;
            12'h038: read_data = cycle_count[31:0];
            12'h03c: read_data = cycle_count[63:32];
            12'h040: read_data = sched_stalls[31:0];
            12'h044: read_data = sched_stalls[63:32];
            12'h048: read_data = fifo_full_cycles[31:0];
            12'h04c: read_data = fifo_full_cycles[63:32];
            12'h050: read_data = out_stalls[31:0];
            12'h054: read_data = out_stalls[63:32];

            // 固定識別碼
            12'h058: read_data = 32'h4d420100;

            // 各 Compute Core 的獨立效能暫存器
            default: begin
                read_resp = SLVERR;

                for (i = 0; i < NUM_CORES; i = i + 1) begin
                    // 每個 Core 使用 32 Bytes 的位址空間
                    if (s_axi_araddr[11:5] == 8 + i) begin
                        case (s_axi_araddr[4:0])
                            5'h00: begin
                                read_data = core_jobs[32*i+:32];
                                read_resp = OKAY;
                            end
                            5'h04: begin
                                read_data = core_work_cycles[64*i+:32];
                                read_resp = OKAY;
                            end
                            5'h08: begin
                                read_data = core_work_cycles[64*i+32+:32];
                                read_resp = OKAY;
                            end
                            5'h0c: begin
                                read_data = core_wait_cycles[64*i+:32];
                                read_resp = OKAY;
                            end
                            5'h10: begin
                                read_data = core_wait_cycles[64*i+32+:32];
                                read_resp = OKAY;
                            end
                        endcase
                    end
                end
            end
        endcase
    end

    // ==================== AXI Read Transaction ====================

    always @(posedge clk) begin
        if (!rst_n) begin
            s_axi_rvalid <= 0;
            s_axi_rdata  <= 0;
            s_axi_rresp  <= OKAY;

            // AR Channel Handshake：保存當下的讀取資料及回應
        end else if (s_axi_arvalid && s_axi_arready) begin
            s_axi_rvalid <= 1;
            s_axi_rdata  <= read_data;
            s_axi_rresp  <= read_resp;

            // R Channel Handshake：完成讀取交易
        end else if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 0;
    end
endmodule
