`timescale 1ns / 1ps
// C-01 | INTERFACE_SPEC I1, I2, I4.4, I5.1 (S1.0 RC1)
// Legal configuration and START are supplied by A. No public parameters.
module coord_gen (
    input  wire clk,
    input  wire rst_n,
    input  wire start,
    input  wire [15:0] width,
    input  wire [15:0] height,
    input  wire signed [23:0] x_min, y_min, x_step, y_step,
    output reg  task_valid,
    input  wire task_ready,
    output wire [79:0] task_data
);
    reg [15:0] col, row;
    reg [15:0] width_q, height_q;
    reg signed [23:0] x_min_q, x_step_q, y_step_q;
    reg [31:0] pixel_id;
    reg signed [23:0] cx, cy;

    assign task_data = {pixel_id, cx, cy};

    always @(posedge clk) begin
        if (!rst_n) begin
            task_valid <= 1'b0;
            col <= 0;
            row <= 0;
            width_q <= 0;
            height_q <= 0;
            x_min_q <= 0;
            x_step_q <= 0;
            y_step_q <= 0;
            pixel_id <= 0;
            cx <= 0;
            cy <= 0;
        end else if (start && !task_valid) begin
            col <= 0;
            row <= 0;
            pixel_id <= 0;
            cx <= x_min;
            cy <= y_min;
            width_q <= width;
            height_q <= height;
            x_min_q <= x_min;
            x_step_q <= x_step;
            y_step_q <= y_step;
            // Defensive guard only; A rejects illegal configurations.
            task_valid <= (width != 0 && height != 0);
        end else if (task_valid && task_ready) begin
            if (col == width_q - 16'd1 && row == height_q - 16'd1) begin
                task_valid <= 1'b0;
            end else begin
                pixel_id <= pixel_id + 32'd1;
                if (col == width_q - 16'd1) begin
                    col <= 0;
                    row <= row + 16'd1;
                    cx <= x_min_q;
                    cy <= cy + y_step_q;
                end else begin
                    col <= col + 16'd1;
                    cx <= cx + x_step_q;
                end
            end
        end
    end
endmodule
