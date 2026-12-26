`timescale 1ns/1ps
// Independent simulation sinks. xorshift32 (13,17,5), one word per cycle.
// Cycles 65..96 are a directed stop. Both adjacent cycles allow all lanes.
module stub_sink #(parameter integer N = 4) (
    input wire clk, rst_n, start,
    input wire [31:0] seed,
    output wire [N-1:0] ready
);
    reg [31:0] state, step;
    wire [31:0] a = state ^ (state << 13);
    wire [31:0] b = a ^ (a >> 17);
    assign ready = !rst_n || (step >= 65 && step <= 96) ? '0 :
                   (step[2:0] == 0 || step == 97) ? '1 : state[N-1:0];

    always @(posedge clk) begin
        if (!rst_n || start) begin
            state <= seed;
            step <= 1;
        end else begin
            state <= b ^ (b << 5);
            step <= step + 1;
        end
    end
endmodule
