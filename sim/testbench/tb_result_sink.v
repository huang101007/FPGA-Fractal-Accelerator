`timescale 1ns / 1ps

module tb_result_sink;

    reg clk = 0;
    reg rst_n = 0;

    reg in_valid = 0;
    wire in_ready;

    reg [31:0] in_pixel_id = 0;
    reg [15:0] in_iter_count = 0;

    reg bram_ready = 1;
    wire bram_we;
    wire [2:0] bram_addr;
    wire [15:0] bram_data;

    wire [31:0] write_count;
    wire address_error;

    // 模擬 BRAM：8 個儲存位置
    reg [15:0] mem [0:7];

    result_sink #(
        .BRAM_DEPTH(8)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_ready(in_ready),
        .in_pixel_id(in_pixel_id),
        .in_iter_count(in_iter_count),
        .bram_ready(bram_ready),
        .bram_we(bram_we),
        .bram_addr(bram_addr),
        .bram_data(bram_data),
        .write_count(write_count),
        .address_error(address_error)
    );

    always #5 clk = ~clk;

    // 模擬 BRAM 同步寫入
    always @(posedge clk) begin
        if (bram_we)
            mem[bram_addr] <= bram_data;
    end

    task send_result;
        input [31:0] id;
        input [15:0] iter;

        begin
            @(negedge clk);
            in_valid = 1;
            in_pixel_id = id;
            in_iter_count = iter;

            @(posedge clk);
            while (!in_ready)
                @(posedge clk);

            @(negedge clk);
            in_valid = 0;
        end
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;

        // Test 1: 亂序寫入
        send_result(3, 25);
        send_result(0, 10);
        send_result(2, 18);
        send_result(1, 15);

        if (mem[0] !== 16'd10 ||
            mem[1] !== 16'd15 ||
            mem[2] !== 16'd18 ||
            mem[3] !== 16'd25 ||
            write_count !== 32'd4) begin
            $display("FAIL: Out-of-order write");
            $finish;
        end

        $display("PASS: Out-of-order write");

        // Test 2: 暫停傳輸
        @(negedge clk);

        bram_ready = 0;
        in_valid = 1;
        in_pixel_id = 4;
        in_iter_count = 30;

        repeat (3) begin
            @(posedge clk);

            if (in_ready !== 1'b0 ||
                bram_we !== 1'b0 ||
                write_count !== 32'd4) begin
                $display("FAIL: Backpressure");
                $finish;
            end
        end

        @(negedge clk);
        bram_ready = 1;

        @(posedge clk);
        @(negedge clk);
        in_valid = 0;

        if (mem[4] !== 16'd30 ||
            write_count !== 32'd5) begin
            $display("FAIL: Resume");
            $finish;
        end

        $display("PASS: Backpressure");

        // Test 3: 最後一個合法位址
        send_result(7, 99);

        if (mem[7] !== 16'd99) begin
            $display("FAIL: Boundary address");
            $finish;
        end

        $display("PASS: Boundary address");

        // Test 4: 超出 BRAM 範圍
        send_result(8, 100);

        if (address_error !== 1'b1 ||
            write_count !== 32'd6 ||
            mem[0] !== 16'd10) begin
            $display("FAIL: Invalid address");
            $finish;
        end

        $display("PASS: Invalid address");

        $display("ALL RESULT SINK TESTS PASSED");
        $finish;
    end

endmodule