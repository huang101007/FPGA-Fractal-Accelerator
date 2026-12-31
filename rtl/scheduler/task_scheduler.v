// 靜態模式依 Pixel ID 指派 Core，動態模式以 Round-Robin 選擇空閒的 Core。
`timescale 1ns / 1ps

module task_scheduler #(
    parameter integer NUM_CORES = 4
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    start,
    // 0: static, 1: dynamic
    input  wire                    dynamic_mode,
    // 上游在 task_ready 為 0 時必須保持 task_valid 與 task_data。
    input  wire                    task_valid,
    output wire                    task_ready,
    // [79:48] Pixel ID， [47:24] cx， [23:0] cy。座標皆為 signed Q4.20。
    input  wire [79:0]             task_data,
    output wire [   NUM_CORES-1:0] core_task_valid,
    input  wire [   NUM_CORES-1:0] core_task_ready,
    output wire [80*NUM_CORES-1:0] core_task_data
);
    // Scheduler 沒有暫存封包。Reset 或 Start 當拍不派工，避免跨 Frame 接收舊任務。
    wire dispatch = rst_n && !start && task_valid;
    wire [31:0] pixel_id = task_data[79:48];

    // grant 表示送出 Valid，只有 lane_fire 才代表 Core 已接收。
    // 靜態模式會等待指定 Core，動態模式只從當拍 Ready 的 Core 中選擇。
    wire [NUM_CORES-1:0] eligible = core_task_ready & {NUM_CORES{dispatch}};
    wire [NUM_CORES-1:0] grant;
    wire [NUM_CORES-1:0] lane_fire = grant & core_task_ready;

    // rr_ptr 記住下一次搜尋的起點。單核也保留一個 bit，值固定為 0。
    localparam PTR_W = NUM_CORES == 4 ? 2 : 1;
    reg  [PTR_W-1:0] rr_ptr;
    wire [PTR_W-1:0] next_ptr;

    generate
        if (NUM_CORES == 1) begin : single_core
            assign grant[0] = dynamic_mode ? eligible[0] : dispatch;
            assign next_ptr = 0;
        end else if (NUM_CORES == 2 || NUM_CORES == 4) begin : multi_core
            // 將 dispatch 移到指定的 lane。例如 N=4 時，ID 4 和 8 都送到 lane 0。
            wire [NUM_CORES-1:0] fixed_grant =
                {{(NUM_CORES - 1){1'b0}}, dispatch} << (pixel_id % NUM_CORES);

            reg [NUM_CORES-1:0] rr_grant;
            reg [PTR_W-1:0] winner;
            integer offset;
            integer lane;

            // 從 rr_ptr 繞一圈。第一次命中後 rr_grant 不再為 0，後續 lane 不會覆寫結果。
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
            // N=2 或 4 時加一溢位自然回到 lane 0。
            assign next_ptr = winner + 1'b1;
        end else begin : invalid_configuration
            // Reject unsupported sizes at elaboration
            NUM_CORES_must_be_1_2_or_4 invalid_size ();
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n || start)
            rr_ptr <= 0;
        else if (dynamic_mode && |lane_fire)
            rr_ptr <= next_ptr;
    end

    // 所有 lane 都看到同一份資料，僅 grant 選中的 lane 有效。
    // 上游只有在某個 Core 確實收下封包時才可前進到下一個 Pixel。
    assign core_task_valid = grant;
    assign core_task_data = {NUM_CORES{task_data}};
    assign task_ready = |lane_fire;
endmodule
