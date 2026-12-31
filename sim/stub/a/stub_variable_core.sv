`timescale 1ns/1ps
// 僅供模擬。原封回傳 80-bit Task，讓 Testbench 能核對任務歸屬與座標。
// 正式 Core 的 Result 是 48 bits，這裡不執行 Mandelbrot 運算。
module stub_variable_core (
    input wire clk, rst_n, task_valid, result_ready,
    input wire [79:0] task_data,
    output wire task_ready, result_valid,
    output reg [79:0] result_data
);
    reg busy;
    reg [3:0] remaining;
    // busy 涵蓋運算與等待下游兩段。remaining 歸零後，直到結果被接收才重新開放派工。
    assign task_ready = rst_n && !busy;
    assign result_valid = busy && remaining == 0;

    always @(posedge clk) begin
        if (!rst_n) begin
            busy <= 0;
            remaining <= 0;
        end else if (task_valid && task_ready) begin
            busy <= 1;
            result_data <= task_data;
            // 用 Pixel ID 的最低兩位決定延遲，讓後派出的任務有機會先完成。
            case (task_data[49:48])
                0: remaining <= 9;
                2: remaining <= 5;
                default: remaining <= 1;
            endcase
        end else if (remaining != 0)
            remaining <= remaining - 1'b1;
        else if (result_valid && result_ready)
            busy <= 0;
    end
endmodule
