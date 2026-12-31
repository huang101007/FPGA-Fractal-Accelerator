`timescale 1ns / 1ps

// 讀取、寫入各自最多允許一筆未完成的交易
module axi_lite_regs #(
    parameter integer NUM_CORES = 4,
    parameter integer CORE_W = 24,
    parameter integer FIFO_DEPTH = 64,
    parameter integer USE_DMA = 0
) (
    input wire clk,
    input wire rst_n,

    // AXI4-Lite：讀寫位址及保護屬性
    input wire [11:0] s_axi_awaddr,
    input wire [11:0] s_axi_araddr,
    input wire [ 2:0] s_axi_awprot,
    input wire [ 2:0] s_axi_arprot,

    // AXI4-Lite：Handshake 訊號
    input wire s_axi_awvalid,
    input wire s_axi_wvalid,
    input wire s_axi_bready,
    input wire s_axi_arvalid,
    input wire s_axi_rready,

    // 寫入資料及 Byte Enable
    input wire [31:0] s_axi_wdata,
    input wire [ 3:0] s_axi_wstrb,

    // AXI4-Lite：Ready 與 Response
    output wire s_axi_awready,
    output wire s_axi_wready,
    output wire s_axi_arready,
    output reg s_axi_bvalid,
    output reg s_axi_rvalid,
    output reg [1:0] s_axi_bresp,
    output reg [1:0] s_axi_rresp,
    output reg [31:0] s_axi_rdata,

    // Mandelbrot 運算參數
    output reg [15:0] width,
    output reg [15:0] height,
    output reg [15:0] max_iter,
    output reg signed [23:0] x_min,
    output reg signed [23:0] y_min,
    output reg signed [23:0] x_step,
    output reg signed [23:0] y_step,
    output reg dynamic_mode,
    output wire [31:0] total_pixels,

    // 運算控制訊號
    output wire start,
    output wire soft_reset,

    // 系統運算狀態
    input wire busy,
    input wire done,
    input wire all_issued,
    input wire [31:0] issued_pixels,
    input wire [31:0] completed_pixels,

    // 整體系統效能統計
    input wire [63:0] cycle_count,
    input wire [63:0] sched_stalls,
    input wire [63:0] fifo_full_cycles,
    input wire [63:0] out_stalls,

    // 各 Compute Core 的效能統計
    input wire [64*NUM_CORES-1:0] core_work_cycles,
    input wire [64*NUM_CORES-1:0] core_wait_cycles,
    input wire [32*NUM_CORES-1:0] core_jobs
);

    // AXI 回應代碼：成功 / Slave Error
    localparam [1:0] OKAY = 2'b00, SLVERR = 2'b10;

    // 將硬體規格封裝成一個 32-bit 暫存器
    localparam [31:0] INFO = {FIFO_DEPTH[14:0], USE_DMA[0], CORE_W[7:0], NUM_CORES[7:0]};

    // AW 和 W 可以分拍、任意順序抵達。have_aw / have_w 分別標記已收下的部分。
    reg active, have_aw, have_w;
    reg [11:0] addr;
    reg [31:0] data;
    reg [ 3:0] strb;

    // 尚未收到對應資訊，且沒有等待完成的寫入回應時，才接受資料
    assign s_axi_awready = active && !have_aw && !s_axi_bvalid;
    assign s_axi_wready  = active && !have_w && !s_axi_bvalid;
    assign s_axi_arready = active && !s_axi_rvalid;

    // 兩份暫存都有效後，下一個上升沿只執行一次寫入。BREADY 延遲不會重送命令。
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

    // CMD 僅使用最低 Byte。若 WSTRB[0] 為 0，mask 會將命令清成 0。
    wire [7:0] command = write_commit && addr == 0 ? masked_data[7:0] : 8'd0;
    localparam [7:0] CMD_START = 1, CMD_RESET = 2, CMD_CLEAR = 4;
    reg [7:0] error_code;

    // Busy 期間寫入設定暫存器時，只有選到有效 Byte 才會報錯。
    wire mode_write = strb[0];
    wire coordinate_write = |strb[2:0];
    wire dimension_or_iter_write = |strb[1:0];
    wire is_coordinate = addr >= 12'h018 && addr <= 12'h024;
    wire numeric_field_selected = is_coordinate ? coordinate_write : dimension_or_iter_write;
    wire field_selected = (addr == 12'h02c) ? mode_write : numeric_field_selected;
    wire cfg_effect = write_commit && cfg_addr && field_selected;

    // 等距取樣沿單一方向移動，檢查首尾就能涵蓋所有座標，負步長也適用。
    // Q4.20 的 3.0 編碼為 3 × 2^20。先擴成 signed 40 bits 再乘加，避免溢位後誤判。
    function axis_ok;
        input [15:0] length;
        input signed [23:0] origin, step;
        reg signed [39:0] first, delta, span, last;
        begin
            first = origin;
            delta = step;
            // length 個取樣點之間只有 length - 1 段。長度為 0 另由 size_ok 拒絕。
            span = (length == 0) ? 40'sd0 : $signed({1'b0, length}) - 40'sd1;
            last = first + span * delta;
            axis_ok = first >= -40'sd3145728 && first <= 40'sd3145728 &&
                      last  >= -40'sd3145728 && last  <= 40'sd3145728;
        end
    endfunction

    wire size_ok = width != 0 && width <= 4096 && height != 0 && height <= 4096 &&
                   total_pixels <= 65536;
    wire coords_ok = axis_ok(width, x_min, x_step) && axis_ok(height, y_min, y_step);
    // START 同時遇到多種錯誤時，依序回報尺寸、迭代上限、座標。
    wire [7:0] config_error = !size_ok      ? 8'd3 :
                              max_iter == 0 ? 8'd4 :
                              !coords_ok    ? 8'd5 :
                                              8'd0;

    // write_commit 當拍直接產生控制脈衝。若 START 與最後一筆像素交付（ET）同拍，
    // 上升沿前 busy 仍為 1，因此拒絕這次 START，不能直接覆蓋舊幀的統計。
    assign start = rst_n && !busy && command == CMD_START && !error_code && !config_error;
    assign soft_reset = rst_n && !busy && command == CMD_RESET;

    // 只記錄第一個錯誤。AXI 的 BRESP 表示位址能否寫入，命令是否成功要看 error_code。
    always @(posedge clk) begin
        if (!rst_n || soft_reset || (!busy && command == CMD_CLEAR)) begin
            error_code <= 0;
        end else if (error_code == 0) begin
            if (busy && (cfg_effect || command != 0))
                error_code <= 1;
            else if (command == CMD_START)
                error_code <= config_error;
            else if (command != 0)
                error_code <= 2;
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
            end else if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 0;
            end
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
        end else if (write_commit && cfg_addr && !busy) begin
            // 未選取的 Byte 保留舊值，選取的 Byte 由 masked_data 取代。
            case (addr)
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
                    // Core i 的基址是 0x100 + 0x20*i。低 5 bits 選欄位，64-bit 計數器低字在前。
                    if (s_axi_araddr[11:5] == 8 + i) begin
                        case (s_axi_araddr[4:0])
                            5'h00: begin
                                read_data = core_jobs[32*i +: 32];
                                read_resp = OKAY;
                            end
                            5'h04: begin
                                read_data = core_work_cycles[64*i +: 32];
                                read_resp = OKAY;
                            end
                            5'h08: begin
                                read_data = core_work_cycles[64*i + 32 +: 32];
                                read_resp = OKAY;
                            end
                            5'h0c: begin
                                read_data = core_wait_cycles[64*i +: 32];
                                read_resp = OKAY;
                            end
                            5'h10: begin
                                read_data = core_wait_cycles[64*i + 32 +: 32];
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
        end else if (s_axi_arvalid && s_axi_arready) begin
            // AR 交接時取快照。同拍寫入同一位址會讀到更新前的值。
            // 即使計數器繼續增加，RREADY 拉高前仍保持這份快照。
            s_axi_rvalid <= 1;
            s_axi_rdata  <= read_data;
            s_axi_rresp  <= read_resp;
        end else if (s_axi_rvalid && s_axi_rready) begin
            s_axi_rvalid <= 0;
        end
    end
endmodule
