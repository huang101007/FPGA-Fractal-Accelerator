// Mandelbrot 運算核心（介面 I4.6，運算規則 I3）
//
// 一次處理一個像素：收下 Task -> 反覆迭代 -> 交出 Result
// 每次迭代固定 3 拍：CHECK（查上限、算乘積）-> TEST（判斷逸出）-> UPDATE（更新 x、y、n）
//
// 數字格式 Q4.F：真實數值 = 整數 / 2^F，F = CORE_W - 4
`timescale 1ns / 1ps

module mandelbrot_core #(
    parameter integer CORE_W = 24  // 核心內部位寬，標準版 24，另允許 16、18、20、32
) (
    input  wire        clk,
    input  wire        rst_n,         // 同步重置，低電位有效

    input  wire [15:0] max_iter,      // 迭代上限 M，接單當拍存下來

    input  wire        task_valid,
    output wire        task_ready,
    input  wire [79:0] task_data,     // {pixel_id[31:0], cx[23:0], cy[23:0]}

    output wire        computing,     // 計算中，不含等待下游的時間

    output wire        result_valid,
    input  wire        result_ready,
    output reg  [47:0] result_data    // {pixel_id[31:0], iteration_count[15:0]}
);

    localparam integer F     = CORE_W - 4;      // 小數位數
    localparam integer PW    = 2 * CORE_W;      // 完整乘積
    localparam integer SW    = 2 * CORE_W + 1;  // 平方和
    localparam integer LW    = 2 * CORE_W + 2;  // 相減與兩倍乘積

    // ==================== 狀態機 ====================
    localparam [2:0] IDLE   = 3'd0;  // 等任務
    localparam [2:0] CHECK  = 3'd1;  // n 到上限就結束，否則算三個乘積
    localparam [2:0] TEST   = 3'd2;  // x^2 + y^2 > 4 就結束
    localparam [2:0] UPDATE = 3'd3;  // 一起更新 x、y、n
    localparam [2:0] OUTPUT = 3'd4;  // 保留結果，直到下游收走

    reg [2:0] state;

    // 非重置時三者恰有一個為 1（I7）。Ready 不看 task_valid，valid 不看 result_ready
    assign task_ready   = rst_n && (state == IDLE);
    assign computing    = (state == CHECK) || (state == TEST) || (state == UPDATE);
    assign result_valid = (state == OUTPUT);

    // ==================== 座標轉成內部格式 ====================
    // 外部固定 Q4.20。內部較窄時丟掉低位（等於算術右移），較寬時在低位補 0
    wire signed [CORE_W-1:0] cx_in, cy_in;

    generate
        if (CORE_W == 16 || CORE_W == 18 || CORE_W == 20 || CORE_W == 24) begin : narrow
            assign cx_in = task_data[47-:CORE_W];
            assign cy_in = task_data[23-:CORE_W];
        end else if (CORE_W == 32) begin : wide
            assign cx_in = {task_data[47:24], 8'd0};
            assign cy_in = {task_data[23:0], 8'd0};
        end else begin : invalid_configuration
            // 故意引用不存在的模組，讓不合法的參數在建置時失敗
            CORE_W_must_be_16_18_20_24_or_32 invalid_width ();
        end
    endgenerate

    // ==================== 工作暫存器 ====================
    reg [31:0]              pixel_id;
    reg [15:0]              limit;      // 存下來的 max_iter
    reg [15:0]              n;          // 已完成的更新次數
    reg signed [CORE_W-1:0] cx, cy;
    reg signed [CORE_W-1:0] x, y;
    reg signed [PW-1:0]     xx, yy, xy; // 規格的 A、B、C，都來自同一組舊的 x、y

    // ==================== 逸出判斷（TEST） ====================
    // 門檻 4 x S^2 = 2^(2F+2)。用完整精度比較，剛好等於 4 不算逸出
    localparam signed [SW-1:0] FOUR = {{(SW - 1) {1'b0}}, 1'b1} << (2 * F + 2);

    wire signed [SW-1:0] radius_sq = xx + yy;
    wire                 escaped   = radius_sq > FOUR;

    // ==================== 下一個 x、y（UPDATE） ====================
    // 先用完整精度合併，再右移一次。運算元都是 signed，會先擴展到 LW 位才計算
    wire signed [LW-1:0] real_t = xx - yy;
    wire signed [LW-1:0] imag_t = xy <<< 1;

    // >>> 把負數往負無限大取整，和參考模型的 floor 相同
    wire signed [LW-1:0] x_full = (real_t >>> F) + cx;
    wire signed [LW-1:0] y_full = (imag_t >>> F) + cy;

    // 沒逸出時兩個二次項的絕對值都不超過 4，加上 |c| <= 3 後落在 [-7, 7]，
    // 放得進 Q4.F，所以 UPDATE 只取低 CORE_W 位。testbench 會檢查高位確實只是符號延伸

    // ==================== 時序邏輯 ====================
    // 只有 state 需要重置，其餘暫存器在接單後才會被使用，且使用前必定重新載入
    always @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
        end else begin
            case (state)
                IDLE:
                if (task_valid) begin
                    pixel_id <= task_data[79:48];
                    cx       <= cx_in;
                    cy       <= cy_in;
                    limit    <= max_iter;
                    x        <= 0;
                    y        <= 0;
                    n        <= 0;
                    state    <= CHECK;
                end

                CHECK:
                if (n == limit) begin  // 上限優先於逸出
                    result_data <= {pixel_id, n};
                    state       <= OUTPUT;
                end else begin
                    xx    <= x * x;
                    yy    <= y * y;
                    xy    <= x * y;
                    state <= TEST;
                end

                TEST:
                if (escaped) begin
                    result_data <= {pixel_id, n};
                    state       <= OUTPUT;
                end else begin
                    state <= UPDATE;
                end

                UPDATE: begin
                    x     <= x_full[CORE_W-1:0];
                    y     <= y_full[CORE_W-1:0];
                    n     <= n + 16'd1;
                    state <= CHECK;
                end

                OUTPUT:  if (result_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end

endmodule
