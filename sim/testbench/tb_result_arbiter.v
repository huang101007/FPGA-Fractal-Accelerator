`timescale 1ns / 1ps

module tb_result_arbiter;

    reg clk = 0;
    reg rst_n = 0;

    reg [3:0] core_valid = 0;
    wire [3:0] core_ready;

    reg [127:0] core_pixel_id;
    reg [63:0] core_iter_count;

    reg out_ready = 0;
    wire out_valid;
    wire [31:0] out_pixel_id;
    wire [15:0] out_iter_count;

    integer i;

    result_arbiter dut (
        .clk(clk),
        .rst_n(rst_n),
        .core_valid(core_valid),
        .core_ready(core_ready),
        .core_pixel_id(core_pixel_id),
        .core_iter_count(core_iter_count),
        .out_ready(out_ready),
        .out_valid(out_valid),
        .out_pixel_id(out_pixel_id),
        .out_iter_count(out_iter_count)
    );

    always #5 clk = ~clk;

    // 自動檢查傳輸結果
    task check_transfer;
        input integer expected_core;
        begin
            @(posedge clk);

            if (out_valid !== 1'b1 ||
                core_ready !== (4'b0001 << expected_core) ||
                out_pixel_id !== (100 + expected_core) ||
                out_iter_count !== (10 + expected_core)) begin

                $display("FAIL: expected Core %0d",
                         expected_core);
                $finish;
            end

            $display("PASS: Core %0d, ID=%0d, ITER=%0d",
                     expected_core,
                     out_pixel_id,
                     out_iter_count);

            @(negedge clk);
        end
    endtask

    // 檢查暫停時資料是否保持
    task check_stall;
        begin
            @(posedge clk);

            if (out_valid !== 1'b1 ||
                core_ready !== 4'b0000 ||
                out_pixel_id !== 32'd102 ||
                out_iter_count !== 16'd12) begin

                $display("FAIL: stall test");
                $finish;
            end

            @(negedge clk);
        end
    endtask

    initial begin
        core_pixel_id = {
            32'd103, 32'd102, 32'd101, 32'd100
        };

        core_iter_count = {
            16'd13, 16'd12, 16'd11, 16'd10
        };

        repeat (2) @(negedge clk);
        rst_n = 1;

        // Test 1: 四個核心同時輸出
        core_valid = 4'b1111;
        out_ready = 1;

        for (i = 0; i < 8; i = i + 1)
            check_transfer(i % 4);

        // Test 2: FIFO 暫停接收
        core_valid = 4'b0100;
        out_ready = 0;

        check_stall();

        // 暫停期間 Core 0 也提出新資料
        core_valid = 4'b0101;

        check_stall();
        check_stall();

        // Test 3: 恢復接收、跳過空閒核心
        out_ready = 1;
        check_transfer(2);

        core_valid = 4'b0001;
        check_transfer(0);

        // Test 4: 所有核心都沒有資料
        core_valid = 0;

        @(posedge clk);

        if (out_valid !== 1'b0 ||
            core_ready !== 4'b0000) begin
            $display("FAIL: idle test");
            $finish;
        end

        $display("ALL TESTS PASSED");
        $finish;
    end

endmodule