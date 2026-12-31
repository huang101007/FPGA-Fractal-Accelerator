// 單核 Testbench：B-T1 定向測試（I8.1 十個點、換 ID、ID 5 封包）
//
// 選項：
//   +TRACE=<case>   印出該案例每一步的 id,n,X,Y,A,B,C,Xnext,Ynext,reason
//   +INJECT=ID      判分器自測：故意弄錯收到的 ID，必須 FAIL
//   +INJECT=N       判分器自測：故意弄錯收到的次數，必須 FAIL
//
// 判分只看握手，不假設核心要花幾拍，所以改變核心的 FSM 不用改這裡
`timescale 1ns / 1ps

module tb_mandelbrot_core;

    localparam integer LW = 2 * 24 + 2;  // W=24 時 UPDATE 合併量的位寬（I3）

    // ==================== DUT ====================
    reg         clk = 0;
    reg         rst_n = 0;
    reg  [15:0] max_iter = 0;
    reg         task_valid = 0;
    wire        task_ready;
    reg  [79:0] task_data = 0;
    wire        computing;
    wire        result_valid;
    reg         result_ready = 0;
    wire [47:0] result_data;

    mandelbrot_core dut (
        .clk         (clk),
        .rst_n       (rst_n),
        .max_iter    (max_iter),
        .task_valid  (task_valid),
        .task_ready  (task_ready),
        .task_data   (task_data),
        .computing   (computing),
        .result_valid(result_valid),
        .result_ready(result_ready),
        .result_data (result_data)
    );

    always #5 clk = ~clk;

    wire task_fire   = rst_n && task_valid && task_ready;
    wire result_fire = rst_n && result_valid && result_ready;

    // ==================== 計分板 ====================
    string       case_name = "reset";
    string       trace_case = "";
    reg   [15:0] expected_n = 0;   // 驅動端在送出任務時提供的獨立答案
    reg   [47:0] inject = 0;

    reg          pending = 0;      // 已接單、還沒收到結果
    reg   [47:0] want = 0;
    reg          held = 0;         // 上一拍結果有效但沒被收走
    reg   [47:0] held_data = 0;
    reg          seen_valid = 0;

    integer      cycle = 0;
    integer      issued = 0;
    integer      completed = 0;
    integer      updates = 0;      // 這個任務實際執行了幾次 UPDATE
    integer      accept_cycle = 0;
    integer      latency = 0;      // 接單到首次看見 result_valid 的拍數
    string       last_update = "", previous_update = "";

    task automatic fail(input string reason);
        $display("FAIL suite=b spec=RC1-v3 case=%s seed=N/A frame=N/A cycle=%0d ID=%0d lane=0 expected=%h actual=%h task=%b/%b result=%b/%b fifo=N/A issued=%0d completed=%0d fsm=%0d n=%0d X=%0d Y=%0d A=%0d B=%0d C=%0d : %s",
                 case_name, cycle, want[47:16], want, result_data, task_valid, task_ready,
                 result_valid, result_ready, issued, completed, dut.state, dut.n, dut.x, dut.y,
                 dut.xx, dut.yy, dut.xy, reason);
        $fatal(1, "Replay: vvp -n <out> +TRACE=%s", case_name);
    endtask

    // 輸入都在下降沿改變，所以上升沿讀到的是穩定的緣前值
    always @(posedge clk) begin : monitor
        reg [47:0] got;
        cycle = cycle + 1;

        if (!rst_n) begin
            pending = 0;
            held    = 0;
        end else begin
            // I7：閒置、計算中、交結果，恰有一個為 1
            if ({task_ready, computing, result_valid} !== 3'b100 &&
                {task_ready, computing, result_valid} !== 3'b010 &&
                {task_ready, computing, result_valid} !== 3'b001)
                fail("ready/computing/valid is not one-hot");

            if (result_valid) begin
                if (!pending) fail("result without a task (duplicate?)");
                if (^result_data === 1'bx) fail("X/Z in result");
                if (held && result_data !== held_data) fail("result changed while waiting");
                if (!seen_valid) begin
                    seen_valid = 1;
                    latency    = cycle - accept_cycle;
                end
            end else if (held) fail("valid dropped before handshake");

            held      = result_valid && !result_ready;
            held_data = result_data;

            if (dut.state == dut.UPDATE) begin
                updates = updates + 1;
                // 縮位前的高位必須只是符號延伸，否則就是溢位
                if (dut.x_full !== {{(LW - 24) {dut.x_full[23]}}, dut.x_full[23:0]} ||
                    dut.y_full !== {{(LW - 24) {dut.y_full[23]}}, dut.y_full[23:0]})
                    fail("overflow in update");
                previous_update = last_update;
                last_update = $sformatf("n=%0d->%0d X=%0d Y=%0d", dut.n, dut.n + 1,
                                        dut.x_full, dut.y_full);
            end

            if (trace_case == case_name) begin
                if (dut.state == dut.CHECK && dut.n == dut.limit)
                    $display("TRACE %0d,%0d,%0d,%0d,,,,,,cap", dut.pixel_id, dut.n, dut.x, dut.y);
                if (dut.state == dut.TEST && dut.escaped)
                    $display("TRACE %0d,%0d,%0d,%0d,%0d,%0d,%0d,,,escape", dut.pixel_id, dut.n,
                             dut.x, dut.y, dut.xx, dut.yy, dut.xy);
                if (dut.state == dut.UPDATE)
                    $display("TRACE %0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,update", dut.pixel_id,
                             dut.n, dut.x, dut.y, dut.xx, dut.yy, dut.xy, dut.x_full, dut.y_full);
            end

            if (result_fire && pending) begin
                got = result_data ^ inject;
                if (got[47:16] !== want[47:16]) fail($sformatf("wrong ID %0d", got[47:16]));
                if (got[15:0] !== want[15:0])
                    fail($sformatf("wrong n %0d, expected %0d", got[15:0], want[15:0]));
                if (updates != want[15:0]) fail($sformatf("%0d updates executed", updates));
                pending   = 0;
                completed = completed + 1;
            end

            if (task_fire) begin
                if (pending) fail("accepted a second task");
                pending      = 1;
                want         = {task_data[79:48], expected_n};
                issued       = issued + 1;
                accept_cycle = cycle;
                seen_valid   = 0;
                updates      = 0;
            end
        end
    end

    // ==================== 驅動端 ====================
    // stall < 0 ：result_ready 從一開始就是 1
    // stall >= 0：看到結果後再等 stall 拍才收
    task automatic run(input string name, input [79:0] packet, input [15:0] limit,
                       input [15:0] answer, input integer stall);
        integer waited, budget;

        case_name    = name;
        expected_n   = answer;
        task_data    = packet;
        max_iter     = limit;
        result_ready = (stall < 0);
        if (task_ready !== 1) fail("idle core is not ready before valid");
        task_valid = 1;
        @(negedge clk);

        // 接單後 valid 已放下，這時弄髒輸入，核心必須只用自己存下來的值
        task_valid = 0;
        task_data  = ~packet;
        max_iter   = ~limit;

        // 計算限時，與下游造成的等待分開計
        waited = 0;
        budget = 32 * (limit + 1) + 128;
        while (pending && result_valid !== 1) begin
            waited = waited + 1;
            if (waited > budget) fail("compute timeout");
            @(negedge clk);
        end

        if (stall >= 0) begin
            repeat (stall) @(negedge clk);
            result_ready = 1;
        end
        @(negedge clk);
        result_ready = 0;
        if (pending) fail("result not delivered");

        $display("  %-8s ID=%-10d M=%-5d n=%-5d latency=%0d", name, packet[79:48], limit, answer,
                 latency);
        if (name == "limit") begin
            $display("           last two updates: %s | %s", previous_update, last_update);
        end
    endtask

    function [79:0] pack(input [31:0] id, input signed [23:0] cx, input signed [23:0] cy);
        pack = {id, cx, cy};
    endfunction

    string inject_name;

    initial begin
        if (!$value$plusargs("TRACE=%s", trace_case)) trace_case = "";
        if ($value$plusargs("INJECT=%s", inject_name)) begin
            if (inject_name == "ID") inject = 48'h000000010000;
            else if (inject_name == "N") inject = 48'h000000000001;
            else $fatal(1, "unknown INJECT=%s", inject_name);
        end

        // 重置期間即使上游提出任務也不能接
        task_valid = 1;
        repeat (3) begin
            @(negedge clk);
            if ({task_ready, computing, result_valid} !== 3'b000) fail("outputs active in reset");
        end
        task_valid = 0;
        rst_n = 1;
        @(negedge clk);

        // I8.1 十個定向點            cx         cy         M      答案  等待
        run("zero",  pack(0,        0,         0),     8,      8,  0);
        run("limit", pack(0,        0,         0), 65535,  65535,  0);
        run("equal", pack(0, -2097152,         0),     8,      8,  3);
        run("plus2", pack(0,  2097152,         0),     8,      2,  1);
        run("plus1", pack(0,  1048576,         0),     8,      3,  0);
        run("imag",  pack(0,        0,   2097152),     8,      2,  2);
        run("first", pack(0,  3145728,   3145728),     8,      1, -1);
        run("cap",   pack(0,  3145728,         0),     1,      1,  0);
        run("mix",   pack(0,  -786432,    104857),    64,     33, -1);
        run("round", pack(0, -1457521,     20971),    64,     46,  5);

        // 同一座標換三個 ID，次數不能變
        run("id_a",  pack(32'h00000001, 1048576, 0), 8, 3,  0);
        run("id_b",  pack(32'h80000000, 1048576, 0), 8, 3, -1);
        run("id_c",  pack(32'hFFFFFFFF, 1048576, 0), 8, 3,  2);

        // I8.1 指定的完整封包，直接寫死位元，檢查拆包與組包
        run("packet", 80'h00000005E9C28F0051EB, 64, 16'h002E, 0);
        if (want !== 48'h00000005002E) fail("result packet differs from I8.1");

        // 結束後再觀察 8 拍，不能多出結果
        repeat (8) @(negedge clk);
        if (issued != 14 || completed != 14) fail("task/result count mismatch");
        $display("PASS suite=b case=B-T1 seed=N/A expected=14 observed=%0d errors=0", completed);
        $finish;
    end

endmodule
