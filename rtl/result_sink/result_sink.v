module result_sink #(
    parameter PIXEL_ID_WIDTH = 32,
    parameter ITER_WIDTH = 16,
    parameter BRAM_DEPTH = 4096,
    parameter ADDR_WIDTH =
        (BRAM_DEPTH <= 1) ? 1 : $clog2(BRAM_DEPTH)
)(
    input wire clk,
    input wire rst_n,

    input wire in_valid,
    output wire in_ready,
    input wire [PIXEL_ID_WIDTH-1:0] in_pixel_id,
    input wire [ITER_WIDTH-1:0] in_iter_count,

    input wire bram_ready,
    output wire bram_we,
    output wire [ADDR_WIDTH-1:0] bram_addr,
    output wire [ITER_WIDTH-1:0] bram_data,

    output reg [31:0] write_count,
    output reg address_error
);

    wire transfer;
    wire address_valid;

    assign in_ready = rst_n && bram_ready;

    assign transfer = in_valid && in_ready;

    assign address_valid =
        (in_pixel_id < BRAM_DEPTH);

    assign bram_we = transfer && address_valid;

    assign bram_addr = in_pixel_id;
    assign bram_data = in_iter_count;

    always @(posedge clk) begin
        if (!rst_n) begin
            write_count <= 0;
            address_error <= 0;
        end
        else if (transfer) begin
            if (address_valid)
                write_count <= write_count + 1'b1;
            else
                address_error <= 1;
        end
    end

endmodule
