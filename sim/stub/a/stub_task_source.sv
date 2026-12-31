`timescale 1ns/1ps
// 僅供模擬。兩個座標隨 ID 一增一減，方便檢查封包是否錯位或交換欄位。
module stub_task_source (
    input wire clk, rst_n, start, ready,
    input wire [31:0] count,
    output reg valid,
    output wire [79:0] data
);
    reg [31:0] id;
    wire [23:0] cx = 24'hF00000 + id[23:0];
    wire [23:0] cy = 24'h012345 - id[23:0];
    assign data = {id, cx, cy};

    // 只有 Handshake 才前進。最後一筆的 ID 是 count - 1，交接後撤下 valid。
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
