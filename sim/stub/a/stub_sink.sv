`timescale 1ns/1ps
// 僅供模擬。xorshift32 每拍更新一次，固定 seed 可重現同一組 Backpressure。
module stub_sink #(parameter integer N = 4) (
    input wire clk, rst_n, start,
    input wire [31:0] seed,
    output wire [N-1:0] ready
);
    reg [31:0] state, step;
    wire [31:0] shift_13 = state ^ (state << 13);
    wire [31:0] shift_17 = shift_13 ^ (shift_13 >> 17);
    wire [31:0] next_state = shift_17 ^ (shift_17 << 5);

    // 一般情況每 8 拍強制放行。第 65 至 96 拍優先全部停住，前後兩拍都放行。
    wire directed_stop = step >= 65 && step <= 96;
    wire release_all = step[2:0] == 0 || step == 97;
    wire [N-1:0] random_ready = release_all ? '1 : state[N-1:0];
    assign ready = (!rst_n || directed_stop) ? '0 : random_ready;

    always @(posedge clk) begin
        if (!rst_n || start) begin
            state <= seed;
            step <= 1;
        end else begin
            state <= next_state;
            step <= step + 1;
        end
    end
endmodule
