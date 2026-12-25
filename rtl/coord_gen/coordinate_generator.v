module coordinate_generator #(
    parameter COORD_WIDTH = 24,
    parameter FRAC_BITS = 20,
    parameter PIXEL_ID_WIDTH = 32,
    parameter IMG_WIDTH_BITS = 16,
    parameter IMG_HEIGHT_BITS = 16
)(
    input wire clk,
    input wire rst_n,
    input wire start,

    input wire [IMG_WIDTH_BITS-1:0] img_width,
    input wire [IMG_HEIGHT_BITS-1:0] img_height,

    input wire signed [COORD_WIDTH-1:0] x_min,
    input wire signed [COORD_WIDTH-1:0] y_min,
    input wire signed [COORD_WIDTH-1:0] x_step,
    input wire signed [COORD_WIDTH-1:0] y_step,

    input wire ready,
    output reg valid,
    output reg [PIXEL_ID_WIDTH-1:0] pixel_id,
    output reg signed [COORD_WIDTH-1:0] cx,
    output reg signed [COORD_WIDTH-1:0] cy,
    output reg done
);

    reg [IMG_WIDTH_BITS-1:0] x;
    reg [IMG_HEIGHT_BITS-1:0] y;

    // 儲存本次影像的設定
    reg [IMG_WIDTH_BITS-1:0] width_q;
    reg [IMG_HEIGHT_BITS-1:0] height_q;
    reg signed [COORD_WIDTH-1:0] x_min_q;
    reg signed [COORD_WIDTH-1:0] x_step_q, y_step_q;

    always @(posedge clk) begin
        if (!rst_n) begin
            x <= 0;
            y <= 0;
            pixel_id <= 0;
            cx <= 0;
            cy <= 0;
            valid <= 0;
            done <= 0;
            width_q <= 0;
            height_q <= 0;
            x_min_q <= 0;
            x_step_q <= 0;
            y_step_q <= 0;
        end
        else begin
            done <= 0;

            // 開始產生座標
            if (start && !valid) begin
                x <= 0;
                y <= 0;
                pixel_id <= 0;
                cx <= x_min;
                cy <= y_min;

                width_q <= img_width;
                height_q <= img_height;
                x_min_q <= x_min;
                x_step_q <= x_step;
                y_step_q <= y_step;

                if (img_width == 0 || img_height == 0) begin
                    valid <= 0;
                    done <= 1;
                end
                else
                    valid <= 1;
            end

            // 成功傳送後才更新資料
            else if (valid && ready) begin

                // 最後一個像素
                if (x == width_q - 1'b1 &&
                    y == height_q - 1'b1) begin
                    valid <= 0;
                    done <= 1;
                end
                else begin
                    pixel_id <= pixel_id + 1'b1;

                    // 換到下一列
                    if (x == width_q - 1'b1) begin
                        x <= 0;
                        y <= y + 1'b1;
                        cx <= x_min_q;
                        cy <= cy + y_step_q;
                    end
                    else begin
                        x <= x + 1'b1;
                        cx <= cx + x_step_q;
                    end
                end
            end
        end
    end

endmodule