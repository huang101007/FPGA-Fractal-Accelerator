// B01：單核 Testbench
//
// 1. 固定測資：10 個已知答案的點（與 D 的 test_reference.py 相同）
// 2. 選配：+VEC=<檔案> 讀入大量測資，每行為 16 進位的 {cx, cy, max_iter, expected}
// 每筆都檢查 pixel_id、迭代次數、花費週期，以及下游沒空時結果是否維持不變
`timescale 1ns / 1ps

module tb_mandelbrot_core;

    reg         clk = 0;
    reg         rst_n = 0;
    reg  [15:0] max_iter = 0;
    reg         task_valid = 0;
    wire        task_ready;
    reg  [79:0] task_data = 0;
    wire        result_valid;
    reg         result_ready = 0;
    wire [47:0] result_data;

    integer checked = 0;

    mandelbrot_core dut (
        .clk         (clk),
        .rst_n       (rst_n),
        .max_iter    (max_iter),
        .task_valid  (task_valid),
        .task_ready  (task_ready),
        .task_data   (task_data),
        .result_valid(result_valid),
        .result_ready(result_ready),
        .result_data (result_data)
    );

    always #5 clk = ~clk;

    // 輸入一律在下降沿改變，避免和 DUT 的上升沿搶時間
    task automatic run_point(input [31:0] id, input signed [23:0] cx, input signed [23:0] cy,
                             input [15:0] limit, input [15:0] expected, input integer stall);
        integer cycles;

        // 送出任務。核心此時應該是空的
        if (task_ready !== 1) $fatal(1, "FAIL id=%0d: core not ready before task", id);
        task_valid = 1;
        task_data  = {id, cx, cy};
        max_iter   = limit;
        @(negedge clk);

        // 任務收下後把輸入弄髒，確認核心用的是自己存下來的值
        task_valid = 0;
        task_data  = ~task_data;
        max_iter   = ~limit;

        cycles = 0;
        while (result_valid !== 1) begin
            if (task_ready !== 0) $fatal(1, "FAIL id=%0d: ready while busy", id);
            if (cycles > limit + 2) $fatal(1, "FAIL id=%0d: timeout", id);
            cycles = cycles + 1;
            @(negedge clk);
        end

        // 下游故意先不收，結果必須維持不變
        repeat (stall + 1) begin
            if (result_valid !== 1 || task_ready !== 0 || result_data !== {id, expected})
                $fatal(1, "FAIL id=%0d cx=%0d cy=%0d max_iter=%0d expected=%0d got id=%0d iter=%0d valid=%b",
                       id, cx, cy, limit, expected, result_data[47:16], result_data[15:0], result_valid);
            if (stall > 0) @(negedge clk);
        end

        // expected 次迭代 + 1 拍判斷結束
        if (cycles != expected + 1)
            $fatal(1, "FAIL id=%0d: took %0d cycles, expected %0d", id, cycles, expected + 1);

        result_ready = 1;
        @(negedge clk);
        result_ready = 0;
        if (result_valid !== 0) $fatal(1, "FAIL id=%0d: result sent twice", id);

        checked = checked + 1;
    endtask

    task automatic run_file(input [8*256-1:0] path);
        integer fd, code;
        reg [23:0] cx, cy;
        reg [15:0] limit, expected;

        fd = $fopen(path, "r");
        if (fd == 0) $fatal(1, "FAIL cannot open %0s", path);
        code = $fscanf(fd, "%h %h %h %h", cx, cy, limit, expected);
        while (code == 4) begin
            run_point(checked, cx, cy, limit, expected, checked % 3);
            code = $fscanf(fd, "%h %h %h %h", cx, cy, limit, expected);
        end
        $fclose(fd);
    endtask

    reg [8*256-1:0] vec_path;
    integer         directed;

    initial begin
        // Reset 期間即使有任務也不能收
        task_valid = 1;
        repeat (3) begin
            @(negedge clk);
            if (task_ready !== 0 || result_valid !== 0) $fatal(1, "FAIL reset outputs");
        end
        task_valid = 0;
        rst_n = 1;
        @(negedge clk);

        //        id            cx         cy        max    答案    等待
        run_point(0,            0,         0,          8,      8, 0);  // c = 0：永遠不動
        run_point(1,      1048576,         0,          8,      3, 1);  // c = 1：0,1,2,5
        run_point(2,      2097152,         0,          8,      2, 2);  // c = 2：0,2,6
        run_point(3,     -2097152,         0,          8,      8, 3);  // c = -2：剛好等於 4，不算逸出
        run_point(4,            0,   2097152,          8,      2, 0);  // c = 2i
        run_point(5,      3145728,   3145728,          8,      1, 0);  // c = 3+3i：第一次就逸出
        run_point(6,      3145728,         0,          1,      1, 0);  // 上限優先於逸出
        run_point(7,      -786432,    104857,         64,     33, 5);  // 一般點
        run_point(8,     -1457521,     20971,         64,     46, 0);  // 捨去順序錯就會算成 45
        run_point(32'hFFFFFFFF, 0,         0,      65535,  65535, 0);  // 計數器上限
        directed = checked;
        $display("PASS directed: %0d points", directed);

        if ($value$plusargs("VEC=%s", vec_path)) begin
            run_file(vec_path);
            if (checked == directed) $fatal(1, "FAIL no vectors read");
            $display("PASS vectors: %0d points", checked - directed);
        end

        $finish;
    end

endmodule
