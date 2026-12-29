// Static and round-robin task dispatch (I4.5, I5.2)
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
    // 判斷是否允許發送任務(不再RESER、沒有START、任務有效)
    wire dispatch = rst_n && !start && task_valid;
    wire [31:0] pixel_id = task_data[79:48];
    // eligible：有資格被選擇
    wire [NUM_CORES-1:0] eligible = core_task_ready & {NUM_CORES{dispatch}};
    // grant：實際被選擇
    wire [NUM_CORES-1:0] grant;
    // lane_fire：成功完成 Handshake
    wire [NUM_CORES-1:0] lane_fire = grant & core_task_ready;
    localparam PTR_W = NUM_CORES == 4 ? 2 : 1;
    // rr_ptr：目前開始搜尋的位置，需要暫存器記憶
    reg  [PTR_W-1:0] rr_ptr;
    // next_ptr：組合電路計算出來的下一個位置
    wire [PTR_W-1:0] next_ptr;

    generate
        if (NUM_CORES == 1) begin : single_core
            assign grant[0] = dynamic_mode ? eligible[0] : dispatch;
            assign next_ptr = 0;
        end else if (NUM_CORES == 2 || NUM_CORES == 4) begin : multi_core
            // Constant power-of-two modulus selects only the low ID bits.
            // 根據 Pixel ID 選擇 Core（多核心靜態情況）
            wire [NUM_CORES-1:0] fixed_grant = {{(NUM_CORES - 1) {1'b0}}, dispatch} << (pixel_id % NUM_CORES);
            //多核心動態情況，使用 Round-Robin 選擇 Core
            // rr_grant	Round-Robin 選擇結果
            reg [NUM_CORES-1:0] rr_grant;
            // winner	被選中的 Core ID
            reg [PTR_W-1:0] winner;
            integer offset;
            // lane	目前正在檢查的 Core ID
            integer lane;
            always @* begin
                rr_grant = 0;
                winner   = 0;
                for (offset = 0; offset < NUM_CORES; offset = offset + 1) begin
                    lane = (rr_ptr + offset) % NUM_CORES;
                    if (eligible[lane] && !(|rr_grant)) begin
                        rr_grant[lane] = 1'b1;
                        winner = lane[PTR_W-1:0];
                    end
                end
            end
            assign grant = dynamic_mode ? rr_grant : fixed_grant;
            // PTR_W wraps at exactly NUM_CORES for 2 and 4 lanes.
            assign next_ptr = winner + 1'b1;
        end else begin : invalid_configuration
            // Reject unsupported sizes at elaboration
            NUM_CORES_must_be_1_2_or_4 invalid_size ();
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n || start) rr_ptr <= 0;
        else if (dynamic_mode && |lane_fire) rr_ptr <= next_ptr;
    end

    assign core_task_valid = grant;
    assign core_task_data = {NUM_CORES{task_data}};
    //any core  Valid and Ready = 1, then task_ready = 1
    //確認被選中的 Core 是否可以接收
    assign task_ready = |lane_fire;
endmodule
