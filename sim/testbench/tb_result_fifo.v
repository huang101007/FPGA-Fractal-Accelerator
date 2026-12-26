`timescale 1ns / 1ps

module tb_result_fifo;

    reg clk = 0;
    reg rst_n = 0;

    reg in_valid = 0;
    wire in_ready;
    reg [31:0] in_pixel_id = 0;
    reg [15:0] in_iter_count = 0;

    wire out_valid;
    reg out_ready = 0;
    wire [31:0] out_pixel_id;
    wire [15:0] out_iter_count;

    wire full;
    wire empty;

    result_fifo #(
        .FIFO_DEPTH(4)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_ready(in_ready),
        .in_pixel_id(in_pixel_id),
        .in_iter_count(in_iter_count),
        .out_valid(out_valid),
        .out_ready(out_ready),
        .out_pixel_id(out_pixel_id),
        .out_iter_count(out_iter_count),
        .full(full),
        .empty(empty)
    );

    always #5 clk = ~clk;

    // 執行一拍並自動檢查結果
    task step;
        input write_en;
        input read_en;
        input [31:0] write_id;
        input expected_ready;
        input expected_valid;
        input [31:0] expected_id;

        begin
            @(negedge clk);

            in_valid = write_en;
            out_ready = read_en;
            in_pixel_id = write_id;
            in_iter_count =
                write_id[15:0] + 16'd100;

            @(posedge clk);

            if (in_ready !== expected_ready ||
                out_valid !== expected_valid) begin
                $display("FAIL: handshake");
                $finish;
            end

            if (expected_valid) begin
                if (out_pixel_id !== expected_id ||
                    out_iter_count !==
                    (expected_id[15:0] + 16'd100)) begin
                    $display("FAIL: wrong data");
                    $finish;
                end
            end

            if (out_valid && out_ready)
                $display("Read ID=%0d",
                         out_pixel_id);
        end
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;

        // Test 1: Empty
        step(0, 1, 0, 1, 0, 0);

        if (empty !== 1'b1) begin
            $display("FAIL: empty");
            $finish;
        end
        $display("PASS: Empty");

        // Test 2: 寫滿四筆
        step(1, 0, 1, 1, 0, 0);
        step(1, 0, 2, 1, 1, 1);
        step(1, 0, 3, 1, 1, 1);
        step(1, 0, 4, 1, 1, 1);

        // 已滿，不能再寫入
        step(1, 0, 5, 0, 1, 1);

        if (full !== 1'b1) begin
            $display("FAIL: full");
            $finish;
        end
        $display("PASS: Full");

        // Test 3: 同拍讀寫與繞回
        step(1, 1, 5, 1, 1, 1);
        step(1, 1, 6, 1, 1, 2);

        // Test 4: 依序讀出剩餘資料
        step(0, 1, 0, 1, 1, 3);
        step(0, 1, 0, 1, 1, 4);
        step(0, 1, 0, 1, 1, 5);
        step(0, 1, 0, 1, 1, 6);

        step(0, 1, 0, 1, 0, 0);

        $display("PASS: Wrap Around");
        $display("PASS: Simultaneous Read/Write");

        // Test 5: 空時同時要求讀寫
        step(1, 1, 7, 1, 0, 0);
        step(1, 1, 8, 1, 1, 7);
        step(0, 1, 0, 1, 1, 8);

        step(0, 1, 0, 1, 0, 0);

        $display("PASS: Empty Read/Write");

        $display("ALL FIFO TESTS PASSED");
        $finish;
    end

endmodule