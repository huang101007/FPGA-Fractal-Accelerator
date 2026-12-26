`timescale 1ns / 1ps

module tb_coordinate_generator;

    reg clk = 0;
    reg rst_n = 0;
    reg start = 0;
    reg ready = 0;

    wire valid;
    wire done;
    wire [31:0] pixel_id;
    wire signed [23:0] cx, cy;

    coordinate_generator dut (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),

        .img_width(16'd3),
        .img_height(16'd2),

        .x_min(-24'sd2097152),
        .y_min(-24'sd1048576),
        .x_step(24'sd1048576),
        .y_step(24'sd1048576),

        .ready(ready),
        .valid(valid),
        .pixel_id(pixel_id),
        .cx(cx),
        .cy(cy),
        .done(done)
    );

    // 每 5ns 改變一次時脈
    always #5 clk = ~clk;

    initial begin
        #20;
        rst_n = 1;
        start = 1;
        ready = 1;

        #10;
        start = 0;

        // 暫停接收資料
        #20;
        ready = 0;

        // 恢復接收資料
        #30;
        ready = 1;

        #100;
        $finish;
    end

    // 顯示成功傳送的資料
    always @(posedge clk) begin
        if (rst_n && valid && ready) begin
            $display("ID=%0d, cx=%f, cy=%f",
                pixel_id,
                $itor(cx)/1048576.0,
                $itor(cy)/1048576.0);
        end

        if (rst_n && done)
            $display("DONE");
    end

endmodule