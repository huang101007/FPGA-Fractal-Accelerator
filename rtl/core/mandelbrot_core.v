// B02：第一版 Mandelbrot 運算核心
//
// 一次處理一個像素：收下座標 -> 反覆迭代 -> 交出迭代次數
// 每個 clock 做一次完整迭代（還沒切 pipeline，時序要等 Vivado 合成後才知道）
//
// 數字格式 Q4.20：24-bit 有號整數，真實數值 = 整數 / 2^20（例如 1.0 = 1048576）
`timescale 1ns / 1ps

module mandelbrot_core #(
    parameter integer COORD_WIDTH    = 24,
    parameter integer FRAC_BITS      = 20,
    parameter integer PIXEL_ID_WIDTH = 32,
    parameter integer ITER_WIDTH     = 16
) (
    input  wire clk,
    input  wire rst_n,  // 同步重置，低電位有效

    // 最大迭代次數（至少為 1），在接收任務的那一拍存下來
    input  wire [ITER_WIDTH-1:0] max_iter,

    // 任務輸入，格式與 task_scheduler 相同：{pixel_id, cx, cy}
    input  wire                                    task_valid,
    output wire                                    task_ready,
    input  wire [PIXEL_ID_WIDTH+2*COORD_WIDTH-1:0] task_data,

    // 結果輸出：{pixel_id, iteration_count}
    output wire                                 result_valid,
    input  wire                                 result_ready,
    output wire [PIXEL_ID_WIDTH+ITER_WIDTH-1:0] result_data
);

    // ==================== 狀態機 ====================
    localparam [1:0] IDLE    = 2'd0;  // 等任務，握手當拍直接載入（簡報的 LOAD 併在這裡）
    localparam [1:0] ITERATE = 2'd1;  // 每拍迭代一次
    localparam [1:0] OUTPUT  = 2'd2;  // 保留結果，直到下游收走

    reg [1:0] state;

    reg [PIXEL_ID_WIDTH-1:0]     pixel_id;
    reg [ITER_WIDTH-1:0]         limit;  // 存下來的 max_iter
    reg [ITER_WIDTH-1:0]         count;  // 已完成的迭代次數
    reg signed [COORD_WIDTH-1:0] cx, cy;
    reg signed [COORD_WIDTH-1:0] x, y;

    // Reset 期間不能舉 Ready，否則上游會以為任務已經送達
    assign task_ready   = rst_n && (state == IDLE);
    assign result_valid = rst_n && (state == OUTPUT);
    assign result_data  = {pixel_id, count};

    // ==================== 一次迭代的運算 ====================
    // 三個乘法都用同一組舊的 x、y。24-bit x 24-bit = 48-bit，小數變成 40 位
    localparam integer PROD_WIDTH = 2 * COORD_WIDTH;

    wire signed [PROD_WIDTH-1:0] xx = x * x;
    wire signed [PROD_WIDTH-1:0] yy = y * y;
    wire signed [PROD_WIDTH-1:0] xy = x * y;

    // 逸出判斷：x^2 + y^2 > 4。用完整精度比較，剛好等於 4 不算逸出
    // 4.0 在 40 位小數下是 2^42
    localparam signed [PROD_WIDTH:0] FOUR = {{(PROD_WIDTH) {1'b0}}, 1'b1} << (2 * FRAC_BITS + 2);
    wire signed [PROD_WIDTH:0] norm    = xx + yy;
    wire                       escaped = norm > FOUR;

    // 先用完整精度相減，最後才捨去小數；順序顛倒會和參考模型差 1
    // >>> 對負數是往負無限大取整，等於 Python 的 //
    wire signed [PROD_WIDTH:0] real_full = (xx - yy) >>> FRAC_BITS;
    wire signed [PROD_WIDTH:0] imag_full = xy >>> (FRAC_BITS - 1);  // 2xy / 2^20 = xy / 2^19

    // 沒逸出時 |x^2 - y^2| 與 |2xy| 都不超過 4，加上 |c| <= 3 最多是 7，
    // 不會超出 Q4.20 的範圍（-8 ~ 8），所以只取低 24 bit 是安全的
    wire signed [COORD_WIDTH-1:0] x_next = real_full[COORD_WIDTH-1:0] + cx;
    wire signed [COORD_WIDTH-1:0] y_next = imag_full[COORD_WIDTH-1:0] + cy;

    // ==================== 時序邏輯 ====================
    always @(posedge clk) begin
        if (!rst_n) begin
            state    <= IDLE;
            pixel_id <= 0;
            limit    <= 0;
            count    <= 0;
            cx       <= 0;
            cy       <= 0;
            x        <= 0;
            y        <= 0;
        end else begin
            case (state)
                IDLE:
                if (task_valid) begin
                    {pixel_id, cx, cy} <= task_data;
                    limit <= max_iter;
                    count <= 0;
                    x     <= 0;
                    y     <= 0;
                    state <= ITERATE;
                end

                ITERATE:
                if (count == limit || escaped) begin
                    state <= OUTPUT;
                end else begin
                    x     <= x_next;
                    y     <= y_next;
                    count <= count + 1'b1;
                end

                OUTPUT:  if (result_ready) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end

endmodule
