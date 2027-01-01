// 單核 Testbench
//
// 預設跑 B-T1 定向、B-T2 精度邊界、B-T3 停頓 32 拍、B-T4 中途重置
// 加上 +POINTS=<D-03 的 points.csv> +SEED=<7|42|2026> 時改跑 B-T5 隨機對拍
//
// 其他選項：
//   +TRACE=<case>                       印出該案例每一步 id,n,X,Y,A,B,C,Xnext,Ynext,reason
//   +REPLAY=<task hex> +M=<M> +N=<答案>  單獨重播一筆並印出每一步（FAIL 時會列出這行）
//   +INJECT=ID 或 +INJECT=N             判分器自測：故意弄錯收到的結果，必須 FAIL
//
// 判分只看握手，不假設結果在第幾拍出現，只檢查延遲不超過推導的上界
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
    string       seed_name = "N/A";
    reg   [15:0] expected_n = 0;   // 驅動端跟著任務一起提供的獨立答案
    reg   [47:0] inject = 0;

    reg          pending = 0;      // 已接單、還沒收到結果
    reg   [79:0] want_task = 0;
    reg   [15:0] want_m = 0;
    reg   [47:0] want = 0;
    reg          held = 0;         // 上一拍結果有效但沒被收走
    reg   [47:0] held_data = 0;
    reg          seen_valid = 0;

    integer      cycle = 0;
    integer      issued = 0;
    integer      completed = 0;
    integer      aborted = 0;      // 被重置作廢的任務，和遺失分開計
    integer      updates = 0;      // 這個任務實際執行了幾次 UPDATE
    integer      accept_cycle = 0;
    integer      latency = 0;      // 接單到首次看見 result_valid 的拍數
    integer      waited = 0;       // 結果有效但沒被收走的拍數
    integer      max_waited = 0;
    // 兩條路徑各自最慢的一筆：[0] 逸出、[1] 達上限
    integer      slow_latency [0:1];
    reg   [79:0] slow_task [0:1];
    reg   [15:0] slow_m [0:1];
    reg   [15:0] slow_n [0:1];
    string       last_update = "", previous_update = "";

    task automatic fail(input string reason);
        $display("FAIL suite=b spec=RC1-v3 case=%s seed=%s frame=N/A cycle=%0d ID=%0d lane=0 expected=%h actual=%h task=%b/%b result=%b/%b fifo=N/A issued=%0d completed=%0d : %s",
                 case_name, seed_name, cycle, want[47:16], want, result_data, task_valid, task_ready,
                 result_valid, result_ready, issued, completed, reason);
        $display("     cx=%0d cy=%0d M=%0d fsm=%0d n=%0d X=%0d Y=%0d A=%0d B=%0d C=%0d Xnext=%0d Ynext=%0d",
                 $signed(want_task[47:24]), $signed(want_task[23:0]), want_m, dut.state, dut.n,
                 dut.x, dut.y, dut.xx, dut.yy, dut.xy, dut.x_full, dut.y_full);
        $fatal(1, "Replay: +REPLAY=%h +M=%0d +N=%0d", want_task, want_m, want[15:0]);
    endtask

    // 輸入都在下降沿改變，所以上升沿讀到的是穩定的緣前值
    always @(posedge clk) begin : monitor
        reg [47:0] got;
        reg        capped;
        cycle = cycle + 1;

        if (!rst_n) begin
            if (pending) aborted = aborted + 1;
            pending = 0;
            held    = 0;
        end else begin
            // I7：閒置、計算中、交結果，恰有一個為 1
            if ({task_ready, computing, result_valid} !== 3'b100 &&
                {task_ready, computing, result_valid} !== 3'b010 &&
                {task_ready, computing, result_valid} !== 3'b001)
                fail("ready/computing/valid is not one-hot");

            if (result_valid) begin
                if (!pending) fail("result without a task (duplicate or stale?)");
                if (^result_data === 1'bx) fail("X/Z in result");
                if (held && result_data !== held_data) fail("result changed while waiting");
                if (!seen_valid) begin
                    seen_valid = 1;
                    latency    = cycle - accept_cycle;
                    // 推導的上界：每次更新 3 拍，達上限再加 2 拍
                    if (latency > 3 * want_m + 2) fail($sformatf("latency %0d over bound", latency));
                    capped = (result_data[15:0] == want_m);
                    if (latency > slow_latency[capped]) begin
                        slow_latency[capped] = latency;
                        slow_task[capped]    = want_task;
                        slow_m[capped]       = want_m;
                        slow_n[capped]       = result_data[15:0];
                    end
                end
                if (!result_ready) waited = waited + 1;
                if (waited > max_waited) max_waited = waited;
            end else begin
                if (held) fail("valid dropped before handshake");
                // 計算限時（I8.2 建議值），與下游造成的等待分開
                if (pending && cycle - accept_cycle > 32 * (want_m + 1) + 128)
                    fail("compute timeout");
            end

            held      = result_valid && !result_ready;
            held_data = result_data;

            if (dut.state == dut.UPDATE) begin
                updates = updates + 1;
                // 縮位前的高位必須只是符號延伸，否則就是溢位
                if (dut.x_full !== {{(LW - 24) {dut.x_full[23]}}, dut.x_full[23:0]} ||
                    dut.y_full !== {{(LW - 24) {dut.y_full[23]}}, dut.y_full[23:0]})
                    fail("overflow in update");
                // B-T2：round 更新到 n=2 時的座標是 I8.1 指定的
                if (case_name == "round" && dut.n == 1 &&
                    (dut.x_full !== 568014 || dut.y_full !== -37329))
                    fail("round differs at n=2");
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

            if (result_fire) begin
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
                want_task    = task_data;
                want_m       = max_iter;
                want         = {task_data[79:48], expected_n};
                issued       = issued + 1;
                accept_cycle = cycle;
                seen_valid   = 0;
                waited       = 0;
                updates      = 0;
            end
        end
    end

    // ==================== 驅動端 ====================
    function [79:0] pack(input [31:0] id, input signed [23:0] cx, input signed [23:0] cy);
        pack = {id, cx, cy};
    endfunction

    // 提出一筆任務並等它被接走。核心此時必須是空的
    task automatic send(input string name, input [79:0] packet, input [15:0] limit,
                        input [15:0] answer);
        case_name  = name;
        task_data  = packet;
        max_iter   = limit;
        expected_n = answer;
        if (rst_n && task_ready !== 1) fail("idle core is not ready before valid");
        task_valid = 1;
        rst_n      = 1;
        @(negedge clk);
        if (!pending) fail("idle core did not accept the task");

        // 接單後弄髒輸入，核心必須只用自己存下來的值
        task_valid = 0;
        task_data  = ~packet;
        max_iter   = ~limit;
        expected_n = ~answer;
    endtask

    // stall < 0 ：result_ready 從一開始就是 1
    // stall >= 0：看到結果後再等 stall 拍才收
    task automatic run(input string name, input [79:0] packet, input [15:0] limit,
                       input [15:0] answer, input integer stall);
        result_ready = (stall < 0);
        send(name, packet, limit, answer);
        while (pending && result_valid !== 1) @(negedge clk);
        if (stall >= 0) begin
            repeat (stall) @(negedge clk);
            result_ready = 1;
        end
        @(negedge clk);
        result_ready = 0;
        if (pending) fail("result not delivered");
        $display("  %-8s ID=%-10d cx=%-8d cy=%-8d M=%-5d n=%-5d latency=%0d", name, packet[79:48],
                 $signed(packet[47:24]), $signed(packet[23:0]), limit, answer, latency);
    endtask

    // ==================== B-T1：I8.1 定向點、換 ID、封包 ====================
    task automatic directed;
        //                          cx         cy         M      答案  等待
        run("zero",  pack(0,        0,         0),     8,      8,  0);
        run("limit", pack(0,        0,         0), 65535,  65535,  0);
        $display("           last two updates: %s | %s", previous_update, last_update);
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
    endtask

    // ==================== B-T2：精度與邊界 ====================
    // 答案來自 D 的 fixed_ref.py，n = 1、2 的點可以手算核對
    task automatic precision;
        integer sx, sy, v;

        // 四象限：實部的正負會改變答案，虛部的正負不會
        for (sx = -1; sx <= 1; sx = sx + 2)
            for (sy = -1; sy <= 1; sy = sy + 2) begin
                run("quad_a", pack(10, sx * 786432, sy * 104857), 64, (sx < 0) ? 33 : 3, 0);
                run("quad_b", pack(11, sx * 314573, sy * 524288), 64, 64, -1);
                run("corner", pack(12, sx * 3145728, sy * 3145728), 8, 1, 0);
            end

        // 正負 3 是合法座標的最外側
        run("edge3", pack(13,  3145728,        0), 8, 1, 0);
        run("edge3", pack(14, -3145728,        0), 8, 1, 0);
        run("edge3", pack(15,        0,  3145728), 8, 1, 0);
        run("edge3", pack(16,        0, -3145728), 8, 1, 0);

        // 半徑剛好 2（不算逸出），以及內外各差 1 LSB
        for (v = -1; v <= 1; v = v + 1) begin
            run("radius", pack(20 + v, 2097152 + v, 0), 64, (v > 0) ? 1 : 2, 0);
            run("radius", pack(23 + v, 0, 2097152 + v), 64, (v > 0) ? 1 : 2, 0);
            run("radius", pack(26 + v, 0, -(2097152 + v)), 64, (v > 0) ? 1 : 2, 0);
            run("radius", pack(29 + v, -(2097152 + v), 0), 64, (v > 0) ? 1 : 64, 0);
        end

        // x、y 都接近根號 2：1482910 在半徑內，1482911 就超出
        for (sx = -1; sx <= 1; sx = sx + 2)
            for (sy = -1; sy <= 1; sy = sy + 2) begin
                run("diag_in",  pack(40, sx * 1482910, sy * 1482910), 64, 2, 0);
                run("diag_out", pack(41, sx * 1482911, sy * 1482911), 64, 1, 0);
            end
    endtask

    // ==================== B-T3：下游停頓 32 拍 ====================
    task automatic stall32;
        integer done_before, issued_before;

        // 計算期間 ready 本來是 1，結果出來前就撤掉
        result_ready = 1;
        send("stall32", pack(100, 1048576, 0), 8, 3);
        repeat (3) @(negedge clk);
        result_ready = 0;

        // 上游已經提出下一筆，在被接走前依規定保持不變
        task_data  = pack(101, 2097152, 0);
        max_iter   = 8;
        expected_n = 2;
        task_valid = 1;

        while (result_valid !== 1) @(negedge clk);
        done_before   = completed;
        issued_before = issued;
        repeat (32) @(negedge clk);  // 這 32 拍由 monitor 逐拍比對整包內容
        if (completed != done_before || issued != issued_before) fail("handshake during stall");

        result_ready = 1;
        @(negedge clk);
        result_ready = 0;
        if (completed != done_before + 1) fail("result not delivered after stall");
        if (waited < 32) fail("stall shorter than 32 cycles");
        if (issued != issued_before) fail("accepted a task in the delivery cycle");
        $display("  stall32  ID=100 held for %0d cycles", waited);

        // 交出結果的下一拍就要能接單
        @(negedge clk);
        if (issued != issued_before + 1) fail("next task not accepted one cycle later");
        task_valid = 0;
        while (result_valid !== 1) @(negedge clk);
        result_ready = 1;
        @(negedge clk);
        result_ready = 0;
        if (completed != done_before + 2) fail("second result not delivered");
        $display("  stall32  ID=101 accepted one cycle after delivery");
    endtask

    // ==================== B-T4：在指定狀態重置 ====================
    task automatic reset_at(input string name, input [2:0] state, input [15:0] at_n,
                            input [31:0] id);
        integer aborted_before, guard;

        aborted_before = aborted;
        result_ready   = 0;
        send(name, pack(id, -1457521, 20971), (state == dut.OUTPUT) ? at_n : 64, 16'hDEAD);
        guard = 0;
        while (!(dut.state == state && dut.n == at_n)) begin
            guard = guard + 1;
            if (guard > 1000) fail("never reached the state to interrupt");
            @(negedge clk);
        end

        // 重置兩個上升緣。這段期間 ready 保持 0，否則核心就算忽略重置，也會因為
        // 結果被收走而回到閒置，看不出錯
        rst_n      = 0;
        task_valid = 1;
        repeat (2) begin
            @(negedge clk);
            if ({task_ready, computing, result_valid} !== 3'b000) fail("outputs active in reset");
        end
        if (aborted != aborted_before + 1) fail("interrupted task not accounted");

        // 解除重置的第一拍就送新 ID，答案必須是 plus1 的 3
        // 從這裡開始 ready 保持 1，舊結果若復活會被 monitor 判錯
        result_ready = 1;
        send(name, pack(id + 32'd1000, 1048576, 0), 8, 3);
        while (pending) @(negedge clk);
        repeat (8) @(negedge clk);
        result_ready = 0;
        $display("  %-8s interrupted at n=%0d, ID=%0d dropped, ID=%0d returned 3", name, at_n, id,
                 id + 1000);
    endtask

    task automatic resets;
        reset_at("rst_chk0", dut.CHECK,  0, 200);
        reset_at("rst_chk2", dut.CHECK,  2, 201);
        reset_at("rst_mul0", dut.TEST,   0, 202);
        reset_at("rst_mul2", dut.TEST,   2, 203);
        reset_at("rst_upd0", dut.UPDATE, 0, 204);
        reset_at("rst_upd2", dut.UPDATE, 2, 205);
        reset_at("rst_out",  dut.OUTPUT, 5, 206);
    endtask

    // ==================== B-T5：D-03 隨機點，連續送、隨機停頓 ====================
    integer    file;
    integer    c_index, c_cx, c_cy, c_m, c_n;
    reg        have_point;

    // 讀一個以逗號或換行結尾的欄位，同時用十進位和十六進位解讀
    // 不用 $fscanf：XSim 2023.2 連續讀兩個負數時會失敗，和 Icarus 不一致
    task automatic read_field(output integer dec, output reg [79:0] hex, output integer length);
        integer ch;
        reg     negative;
        dec = 0;
        hex = 0;
        length = 0;
        negative = 0;
        ch = $fgetc(file);
        while (ch != 44 && ch != 10 && ch != -1) begin  // 逗號、換行、檔尾
            length = length + 1;
            if (ch == 45) negative = 1;  // 負號
            if (ch >= 48 && ch <= 57) begin  // 0-9
                dec = dec * 10 + (ch - 48);
                hex = (hex << 4) | (ch - 48);
            end
            if (ch >= 65 && ch <= 70) hex = (hex << 4) | (ch - 55);  // A-F
            ch = $fgetc(file);
        end
        if (negative) dec = -dec;
    endtask

    // 欄位順序：seed,index,case,pixel_id,cx_raw,cy_raw,M,W,n,task_hex,result_hex
    task automatic next_point(input integer seed);
        integer    c_seed, c_id, c_w, skip, length, first;
        reg [79:0] c_task, c_result, hex;

        read_field(c_seed, hex, first);
        have_point = (first != 0);
        if (have_point) begin
            read_field(c_index, hex, length);
            read_field(skip, hex, length);
            read_field(c_id, hex, length);
            read_field(c_cx, hex, length);
            read_field(c_cy, hex, length);
            read_field(c_m, hex, length);
            read_field(c_w, hex, length);
            read_field(c_n, hex, length);
            read_field(skip, c_task, length);
            read_field(skip, c_result, length);
            // 十進位欄位和 D 打包好的封包必須互相吻合，讀錯或檔案損壞都會在這裡停下
            if (c_seed != seed || c_w != 24 || c_task !== pack(c_id, c_cx, c_cy) ||
                c_result !== {32'd0, c_id[31:0], c_n[15:0]})
                fail("points.csv row is inconsistent");
        end
    endtask

    // D 的單點都是 ID 0，這裡改用列號當 ID，才測得出 ID 錯置
    task automatic offer_point;
        task_data  = pack(c_index, c_cx, c_cy);
        max_iter   = c_m;
        expected_n = c_n;
        task_valid = 1;
    endtask

    task automatic random_points(input string path, input integer seed, output integer total);
        integer rng, blocked, ch;
        reg     accepted;

        file = $fopen(path, "r");
        if (file == 0) $fatal(1, "FAIL cannot open %s", path);
        ch = $fgetc(file);
        while (ch != 10 && ch != -1) ch = $fgetc(file);  // 跳過標題列
        case_name = "B-T5";
        rng       = seed;
        blocked   = 0;
        total     = 0;
        next_point(seed);
        if (have_point) offer_point();

        while (task_valid || pending) begin
            // 有界亂數：最多連續擋 7 拍，每 8 拍至少收一次
            result_ready = ($random(rng) % 4 == 0) || (blocked == 7);
            blocked      = result_ready ? 0 : blocked + 1;
            @(posedge clk);
            accepted = task_fire;
            @(negedge clk);
            if (accepted) begin
                total = total + 1;
                next_point(seed);
                if (have_point) offer_point();
                else task_valid = 0;
            end
        end
        result_ready = 0;
        $fclose(file);
    endtask

    // ==================== 主流程 ====================
    string inject_name, points_path;
    integer seed, total, replay_n, replay_m, i;
    reg [79:0] replay_task;

    initial begin
        slow_latency[0] = 0;
        slow_latency[1] = 0;
        if (!$value$plusargs("TRACE=%s", trace_case)) trace_case = "";
        if ($value$plusargs("INJECT=%s", inject_name)) begin
            if (inject_name == "ID") inject = 48'h000000010000;
            else if (inject_name == "N") inject = 48'h000000000001;
            else $fatal(1, "FAIL unknown INJECT=%s", inject_name);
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

        if ($value$plusargs("REPLAY=%h", replay_task)) begin
            if (!$value$plusargs("M=%d", replay_m) || !$value$plusargs("N=%d", replay_n))
                $fatal(1, "FAIL +REPLAY needs +M and +N");
            trace_case = "replay";
            run("replay", replay_task, replay_m, replay_n, -1);
            $display("PASS suite=b case=replay seed=N/A expected=1 observed=%0d errors=0", completed);
        end else if ($value$plusargs("POINTS=%s", points_path)) begin
            if (!$value$plusargs("SEED=%d", seed)) $fatal(1, "FAIL +POINTS needs +SEED");
            seed_name = $sformatf("%0d", seed);
            random_points(points_path, seed, total);
            repeat (8) @(negedge clk);
            if (total < 1000) fail("fewer than 1000 points");
            if (issued != total || completed != total) fail("task/result count mismatch");
            for (i = 0; i <= 1; i = i + 1)
                $display("  slowest %s ID=%0d latency=%0d bound=%0d, trace: +REPLAY=%h +M=%0d +N=%0d",
                         i ? "cap" : "escape", slow_task[i][79:48], slow_latency[i],
                         3 * slow_m[i] + 2, slow_task[i], slow_m[i], slow_n[i]);
            $display("  longest wait=%0d", max_waited);
            $display("PASS suite=b case=B-T5 seed=%0d expected=%0d observed=%0d errors=0", seed,
                     total, completed);
        end else begin
            $display("B-T1 directed");
            directed();
            $display("B-T2 precision");
            precision();
            $display("B-T3 stall");
            stall32();
            $display("B-T4 reset");
            resets();

            // 14 定向 + 36 精度 + 2 停頓 + 7 重置後的新任務，另有 7 筆被重置作廢
            repeat (8) @(negedge clk);
            if (completed != 59 || aborted != 7 || issued != 66)
                fail($sformatf("count mismatch, aborted=%0d", aborted));
            $display("PASS suite=b case=B-T1..T4 seed=N/A expected=59 observed=%0d errors=0",
                     completed);
        end
        $finish;
    end

endmodule
