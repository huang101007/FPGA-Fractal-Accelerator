module result_arbiter #(
    parameter NUM_CORES = 4,
    parameter PIXEL_ID_WIDTH = 32,
    parameter ITER_WIDTH = 16
)(
    input wire clk,
    input wire rst_n,

    // 接收各核心的結果
    input wire [NUM_CORES-1:0] core_valid,
    output reg [NUM_CORES-1:0] core_ready,

    input wire [NUM_CORES*PIXEL_ID_WIDTH-1:0]
        core_pixel_id,
    input wire [NUM_CORES*ITER_WIDTH-1:0]
        core_iter_count,

    // 輸出給 FIFO
    input wire out_ready,
    output reg out_valid,
    output reg [PIXEL_ID_WIDTH-1:0] out_pixel_id,
    output reg [ITER_WIDTH-1:0] out_iter_count
);

    localparam SEL_WIDTH =
        (NUM_CORES <= 1) ? 1 : $clog2(NUM_CORES);

    reg [SEL_WIDTH-1:0] rr_ptr;
    reg [SEL_WIDTH-1:0] selected;

    reg locked;
    reg [SEL_WIDTH-1:0] locked_sel;

    reg found;
    integer i;
    integer idx;

    // 選擇要接收的核心
    always @(*) begin
        core_ready = 0;
        out_valid = 0;
        out_pixel_id = 0;
        out_iter_count = 0;
        selected = 0;
        found = 0;
        idx = 0;

        if (locked) begin
            selected = locked_sel;
            found = core_valid[locked_sel];
        end
        else begin
            // Round-Robin 搜尋
            for (i = 0; i < NUM_CORES; i = i + 1) begin
                idx = rr_ptr + i;

                if (idx >= NUM_CORES)
                    idx = idx - NUM_CORES;

                if (!found && core_valid[idx]) begin
                    selected = idx;
                    found = 1;
                end
            end
        end

        if (found) begin
            out_valid = 1;

            out_pixel_id =
                core_pixel_id[
                    selected*PIXEL_ID_WIDTH
                    +: PIXEL_ID_WIDTH
                ];

            out_iter_count =
                core_iter_count[
                    selected*ITER_WIDTH
                    +: ITER_WIDTH
                ];

            core_ready[selected] = out_ready;
        end
    end

    // 更新仲裁順序
    always @(posedge clk) begin
        if (!rst_n) begin
            rr_ptr <= 0;
            locked <= 0;
            locked_sel <= 0;
        end
        else if (out_valid && out_ready) begin
            locked <= 0;

            if (selected == NUM_CORES - 1)
                rr_ptr <= 0;
            else
                rr_ptr <= selected + 1'b1;
        end
        else if (out_valid && !out_ready) begin
            // FIFO 無法接收時鎖定目前資料
            locked <= 1;
            locked_sel <= selected;
        end
    end

endmodule