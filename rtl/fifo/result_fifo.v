module result_fifo #(
    parameter PIXEL_ID_WIDTH = 32,
    parameter ITER_WIDTH = 16,
    parameter FIFO_DEPTH = 16
)(
    input wire clk,
    input wire rst_n,

    // Arbiter 傳入資料
    input wire in_valid,
    output wire in_ready,
    input wire [PIXEL_ID_WIDTH-1:0] in_pixel_id,
    input wire [ITER_WIDTH-1:0] in_iter_count,

    // 傳送給 Result Sink
    output wire out_valid,
    input wire out_ready,
    output wire [PIXEL_ID_WIDTH-1:0] out_pixel_id,
    output wire [ITER_WIDTH-1:0] out_iter_count,

    output wire full,
    output wire empty
);

    localparam DATA_WIDTH =
        PIXEL_ID_WIDTH + ITER_WIDTH;

    localparam PTR_WIDTH =
        (FIFO_DEPTH <= 1) ? 1 : $clog2(FIFO_DEPTH);

    // FIFO 儲存空間
    reg [DATA_WIDTH-1:0] mem [0:FIFO_DEPTH-1];

    reg [PTR_WIDTH-1:0] wr_ptr;
    reg [PTR_WIDTH-1:0] rd_ptr;
    reg [PTR_WIDTH:0] count;

    wire push;
    wire pop;

    assign full = (count == FIFO_DEPTH);
    assign empty = (count == 0);

    // Ready / Valid Handshake
    assign out_valid = !empty;
    assign in_ready = !full || pop;

    assign push = in_valid && in_ready;
    assign pop = out_valid && out_ready;

    assign {out_pixel_id, out_iter_count} =
        empty ? {DATA_WIDTH{1'b0}} : mem[rd_ptr];

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr <= 0;
            rd_ptr <= 0;
            count <= 0;
        end
        else begin

            // 寫入資料
            if (push) begin
                mem[wr_ptr] <= {
                    in_pixel_id,
                    in_iter_count
                };

                if (wr_ptr == FIFO_DEPTH - 1)
                    wr_ptr <= 0;
                else
                    wr_ptr <= wr_ptr + 1'b1;
            end

            // 讀出資料
            if (pop) begin
                if (rd_ptr == FIFO_DEPTH - 1)
                    rd_ptr <= 0;
                else
                    rd_ptr <= rd_ptr + 1'b1;
            end

            // 更新資料數量
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end

endmodule