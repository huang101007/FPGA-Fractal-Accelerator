`timescale 1ns/1ps
// Simulation only. Echo the whole packet so the sink can check data ownership.
module stub_variable_core (
    input wire clk, rst_n, task_valid, result_ready,
    input wire [79:0] task_data,
    output wire task_ready, result_valid,
    output reg [79:0] result_data
);
    reg busy;
    reg [3:0] remaining;
    assign task_ready = rst_n && !busy;
    assign result_valid = busy && remaining == 0;

    always @(posedge clk) begin
        if (!rst_n) begin
            busy <= 0;
            remaining <= 0;
        end else if (task_valid && task_ready) begin
            busy <= 1;
            result_data <= task_data;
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
