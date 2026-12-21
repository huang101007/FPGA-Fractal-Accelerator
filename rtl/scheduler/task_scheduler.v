//v1(26/12/20)：靜態排程測試
`timescale 1ns / 1ps

module task_scheduler #(
    parameter integer NUM_CORES = 4
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    start,
    // 0: static, 1: dynamic
    input  wire                    dynamic_mode,
    //Valid-Ready Handshake
    input  wire                    task_valid,
    output wire                    task_ready,
    //32-bit Pixel ID + 24-bit x coordination +24-bit y coordination = 80-bit task data
    input  wire [            79:0] task_data,
    output wire [   NUM_CORES-1:0] core_task_valid,
    input  wire [   NUM_CORES-1:0] core_task_ready,
    output wire [80*NUM_CORES-1:0] core_task_data
);
    // Static dispatch has no storage: the source holds the packet until fire
    // 判斷是否允許發送任務
    wire dispatch = rst_n && !start && task_valid && !dynamic_mode;
    wire [31:0] pixel_id = task_data[79:48];

    generate
        if (NUM_CORES == 1) begin : single_core
            assign core_task_valid[0] = dispatch;
        end else if (NUM_CORES == 2 || NUM_CORES == 4) begin : multi_core
            // Constant power-of-two modulus selects only the low ID bits.
            // 根據 Pixel ID 選擇 Core（多核心情況）
            assign core_task_valid = {{(NUM_CORES - 1) {1'b0}}, dispatch} << (pixel_id % NUM_CORES);
        end else begin : invalid_configuration
            // Reject unsupported sizes at elaboration
            NUM_CORES_must_be_1_2_or_4 invalid_size ();
        end
    endgenerate

    assign core_task_data = {NUM_CORES{task_data}};
    //any core  Valid and Ready = 1, then task_ready = 1
    //確認被選中的 Core 是否可以接收
    assign task_ready = |(core_task_valid & core_task_ready);
endmodule
