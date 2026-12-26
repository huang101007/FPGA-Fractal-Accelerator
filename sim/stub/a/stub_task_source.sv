`timescale 1ns/1ps
// Simulation only. Each ID determines two distinct coordinate fields.
module stub_task_source (
    input wire clk, rst_n, start, ready,
    input wire [31:0] count,
    output reg valid,
    output wire [79:0] data
);
    reg [31:0] id;
    assign data = {id, 24'hF00000 + id[23:0], 24'h012345 - id[23:0]};
    always @(posedge clk) begin
        if (!rst_n || start) begin
            id <= 0;
            valid <= rst_n && start && count != 0;
        end else if (valid && ready) begin
            id <= id + 1;
            valid <= id + 1 < count;
        end
    end
endmodule
