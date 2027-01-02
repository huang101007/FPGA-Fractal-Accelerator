// 多核 Testbench（B-T6）
//
// N 顆真核心，接上 A 的排程器和 C 的仲裁器。從每一顆核心的角度記錄：
// 接到哪個任務、算了幾拍、等了幾拍。任務和結果一律用實際握手配對，不猜延遲
//
// 預設：同時完成、各核等待不同拍數、仲裁輪替、出口停 32 拍、兩種排程的小圖
// +VECTORS=<multicore.py matrix 輸出的 vectors 資料夾>
//                       跑 T5 的圖，順序和 tb_mb_top 相同，LANE 行可以直接比對
// 再加 +LONG_SEED=<7|42|2026>   改跑 T6 的 100 幀
// +WATCH=<frame>        印出該幀每個任務的接單、算完、交出時間
//
// 核心數用參數 N 設定（1、2、4）
`timescale 1ns / 1ps

module tb_core_lanes #(
    parameter integer N = 4
);

    localparam integer MAX = 65536;
    localparam integer S = 1048576;  // Q4.20 的 1.0

    // ==================== 連線 ====================
    reg             clk = 0;
    reg             rst_n = 0;
    reg             start = 0;
    reg             dynamic_mode = 0;
    reg  [    15:0] max_iter = 0;

    reg             task_valid = 0;    // 上游（代替座標產生器）
    wire            task_ready;
    reg  [    79:0] task_data = 0;
    reg             sink_ready = 0;    // 下游（代替 FIFO）

    reg             direct = 0;        // 1：跳過排程器，由 TB 直接派工給各核心
    reg  [   N-1:0] direct_valid = 0;
    reg  [80*N-1:0] direct_data = 0;
    reg             manual = 0;        // 1：跳過仲裁器，由 TB 控制各核心的 ready
    reg  [   N-1:0] manual_ready = 0;

    wire [   N-1:0] sched_valid;
    wire [80*N-1:0] sched_data;
    wire [   N-1:0] arb_core_ready;
    wire            arb_valid;
    wire [    47:0] arb_data;

    wire [   N-1:0] lane_task_valid = direct ? direct_valid : sched_valid;
    wire [80*N-1:0] lane_task_data = direct ? direct_data : sched_data;
    wire [   N-1:0] lane_task_ready;
    wire [   N-1:0] lane_computing;
    wire [   N-1:0] lane_valid;
    wire [   N-1:0] lane_ready = manual ? manual_ready : arb_core_ready;
    wire [48*N-1:0] lane_data;

    task_scheduler #(.NUM_CORES(N)) scheduler (
        .clk            (clk),
        .rst_n          (rst_n),
        .start          (start),
        .dynamic_mode   (dynamic_mode),
        .task_valid     (task_valid),
        .task_ready     (task_ready),
        .task_data      (task_data),
        .core_task_valid(sched_valid),
        .core_task_ready(lane_task_ready),
        .core_task_data (sched_data)
    );

    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : lanes
            mandelbrot_core core (
                .clk         (clk),
                .rst_n       (rst_n),
                .max_iter    (max_iter),
                .task_valid  (lane_task_valid[g]),
                .task_ready  (lane_task_ready[g]),
                .task_data   (lane_task_data[80*g+:80]),
                .computing   (lane_computing[g]),
                .result_valid(lane_valid[g]),
                .result_ready(lane_ready[g]),
                .result_data (lane_data[48*g+:48])
            );
        end
    endgenerate

    result_arbiter #(.NUM_CORES(N)) arbiter (
        .clk              (clk),
        .rst_n            (rst_n),
        .start            (start),
        .core_result_valid(manual ? {N{1'b0}} : lane_valid),
        .core_result_ready(arb_core_ready),
        .core_result_data (lane_data),
        .arb_valid        (arb_valid),
        .arb_ready        (sink_ready),
        .arb_data         (arb_data)
    );

    always #5 clk = ~clk;

    // ==================== 紀錄 ====================
    reg [79:0] tasks   [0:MAX-1];  // 這一幀應該派出的任務，用 ID 當索引
    reg [47:0] results [0:MAX-1];  // D 的答案
    reg        issued  [0:MAX-1];
    reg        seen    [0:MAX-1];

    string  image = "reset";
    integer frame = 0, pixels = 0, cycle = 0, sent = 0, returned = 0, total = 0;
    integer watch = -1;

    // 每顆核心各一份。lane_id 是手上任務的 ID，-1 表示沒有
    integer    lane_id      [0:N-1];
    integer    accept_cycle [0:N-1];
    integer    valid_cycle  [0:N-1];
    reg        held         [0:N-1];
    reg [47:0] held_data    [0:N-1];

    // jobs、work、wait 逐拍數，和規格 I7 的硬體計數器同定義
    // job_work、job_wait 由每個任務的時間點相減再加總，兩種算法必須一致
    integer jobs[0:N-1], work[0:N-1], waits[0:N-1], job_work[0:N-1], job_wait[0:N-1];

    integer    conflicts = 0;    // 兩顆以上同時有結果的拍數
    integer    all_valid = 0;    // N 顆全部同時有結果的拍數
    integer    max_wait = 0;
    reg        arb_held = 0;
    reg [47:0] arb_held_data = 0;

    // 每種排程模式中，最忙和最閒的核心差最多的一幀
    integer worst_gap[0:1], worst_frame[0:1], worst_slow[0:1], worst_fast[0:1];
    integer worst_jobs[0:1][0:1], worst_work[0:1][0:1], worst_wait[0:1][0:1];

    // 單核時算完一個任務要幾拍（docs/core_notes.md），旁邊的核心不應該影響它
    function integer single_core_work(input integer n, input integer limit);
        single_core_work = (n == limit) ? 3 * n + 1 : 3 * n + 2;
    endfunction

    task automatic fail(input integer lane, input string reason);
        $display("FAIL suite=b spec=RC1-v3 case=%s seed=N/A frame=%0d cycle=%0d ID=%0d lane=%0d expected=%h actual=%h task=%b/%b result=%b/%b fifo=N/A issued=%0d completed=%0d : %s",
                 image, frame, cycle, lane_id[lane], lane,
                 (lane_id[lane] >= 0) ? results[lane_id[lane]] : 48'd0, lane_data[48*lane+:48],
                 lane_task_valid, lane_task_ready, lane_valid, lane_ready, sent, returned, reason);
        $display("     N=%0d mode=%0d M=%0d computing=%b arb=%b/%b %h", N, dynamic_mode, max_iter,
                 lane_computing, arb_valid, sink_ready, arb_data);
        if (lane_id[lane] >= 0)
            $display("     Same task on one core: tb_mandelbrot_core +REPLAY=%h +M=%0d +N=%0d",
                     tasks[lane_id[lane]], max_iter, results[lane_id[lane]][15:0]);
        $fatal(1, "Stopped at the first error");
    endtask

    // 輸入都在下降沿改變，所以上升沿讀到的是穩定的緣前值
    always @(posedge clk) begin : monitor
        integer    i, id, valids, fired;
        reg [47:0] got;
        cycle = cycle + 1;
        valids = 0;
        fired = 0;

        if (rst_n) begin
            for (i = 0; i < N; i = i + 1) begin
                got = lane_data[48*i+:48];

                if ({lane_task_ready[i], lane_computing[i], lane_valid[i]} !== 3'b100 &&
                    {lane_task_ready[i], lane_computing[i], lane_valid[i]} !== 3'b010 &&
                    {lane_task_ready[i], lane_computing[i], lane_valid[i]} !== 3'b001)
                    fail(i, "ready/computing/valid is not one-hot");
                if (lane_computing[i]) work[i] = work[i] + 1;

                // ---------- 結果 ----------
                if (lane_valid[i]) begin
                    valids = valids + 1;
                    if (lane_id[i] < 0) fail(i, "result without a task");
                    if (held[i] && got !== held_data[i]) fail(i, "result changed while waiting");
                    if (got !== results[lane_id[i]]) fail(i, "wrong result inside the core");
                    if (!held[i]) begin
                        valid_cycle[i] = cycle;
                        if (cycle - accept_cycle[i] - 1 != single_core_work(got[15:0], max_iter))
                            fail(i, "compute time differs from a single core");
                    end
                    if (!lane_ready[i]) waits[i] = waits[i] + 1;
                end else if (held[i]) fail(i, "valid dropped before handshake");

                if (lane_valid[i] && lane_ready[i]) begin
                    fired = fired + 1;
                    id    = lane_id[i];
                    if (!manual && (!arb_valid || arb_data !== got))
                        fail(i, "arbiter output is not the granted lane");
                    if (seen[id]) fail(i, "duplicate result");
                    seen[id] = 1;
                    returned = returned + 1;
                    job_work[i] = job_work[i] + valid_cycle[i] - accept_cycle[i] - 1;
                    job_wait[i] = job_wait[i] + cycle - valid_cycle[i];
                    if (cycle - valid_cycle[i] > max_wait) max_wait = cycle - valid_cycle[i];
                    if (watch == frame)
                        $display("JOB frame=%0d lane=%0d ID=%0d n=%0d accept=%0d valid=%0d deliver=%0d work=%0d wait=%0d",
                                 frame, i, id, got[15:0], accept_cycle[i], valid_cycle[i], cycle,
                                 valid_cycle[i] - accept_cycle[i] - 1, cycle - valid_cycle[i]);
                    lane_id[i] = -1;
                end
                held[i]      = lane_valid[i] && !lane_ready[i];
                held_data[i] = got;

                // ---------- 接單 ----------
                if (lane_task_valid[i] && lane_task_ready[i]) begin
                    id = lane_task_data[80*i+48+:32];
                    if (lane_id[i] >= 0) fail(i, "accepted a second task");
                    if (id < 0 || id >= pixels) fail(i, "task ID out of range");
                    if (issued[id]) fail(i, "task issued twice");
                    if (lane_task_data[80*i+:80] !== tasks[id]) fail(i, "task wrong before the core");
                    if (!direct && !dynamic_mode && id % N != i) fail(i, "static task on the wrong lane");
                    issued[id]      = 1;
                    lane_id[i]      = id;
                    accept_cycle[i] = cycle;
                    jobs[i]         = jobs[i] + 1;
                    sent            = sent + 1;
                end
            end

            if (valids > 1) conflicts = conflicts + 1;
            if (valids == N) all_valid = all_valid + 1;

            // ---------- 仲裁器 ----------
            if (!manual) begin
                if (fired != ((arb_valid && sink_ready) ? 1 : 0)) fail(0, "arbiter handshake count");
                if (arb_held && (!arb_valid || arb_data !== arb_held_data))
                    fail(0, "arbiter changed its choice while stalled");
            end
            arb_held      = !manual && arb_valid && !sink_ready;
            arb_held_data = arb_data;
        end
    end

    // ==================== 幀的開始與結束 ====================
    task automatic begin_frame(input string name, input integer count, input integer limit,
                               input integer mode);
        integer i;
        frame        = frame + 1;
        image        = name;
        pixels       = count;
        max_iter     = limit;
        dynamic_mode = mode;
        sent         = 0;
        returned     = 0;
        for (i = 0; i < count; i = i + 1) begin
            issued[i] = 0;
            seen[i]   = 0;
        end
        for (i = 0; i < N; i = i + 1) begin
            jobs[i]     = 0;
            work[i]     = 0;
            waits[i]    = 0;
            job_work[i] = 0;
            job_wait[i] = 0;
        end
        @(negedge clk);
        start = 1;
        @(negedge clk);
        start = 0;
        cycle = 0;
    endtask

    task automatic finish_frame;
        integer i, slow, fast, side, lane;
        repeat (8) @(negedge clk);  // 不能再多出結果
        if (returned != pixels || sent != pixels) fail(0, "task/result count mismatch");
        slow = 0;
        fast = 0;
        for (i = 0; i < N; i = i + 1) begin
            if (lane_id[i] != -1) fail(i, "lane not drained");
            if (job_work[i] != work[i] || job_wait[i] != waits[i])
                fail(i, "per-task times do not add up to the counters");
            if (work[i] + waits[i] > work[slow] + waits[slow]) slow = i;
            if (work[i] + waits[i] < work[fast] + waits[fast]) fast = i;
            $display("LANE frame=%0d lane=%0d jobs=%0d work=%0d wait=%0d", frame, i, jobs[i],
                     work[i], waits[i]);
        end
        total = total + returned;
        i     = work[slow] + waits[slow] - work[fast] - waits[fast];
        if (i > worst_gap[dynamic_mode]) begin
            worst_gap[dynamic_mode]   = i;
            worst_frame[dynamic_mode] = frame;
            worst_slow[dynamic_mode]  = slow;
            worst_fast[dynamic_mode]  = fast;
            for (side = 0; side <= 1; side = side + 1) begin
                lane = side ? fast : slow;
                worst_jobs[dynamic_mode][side] = jobs[lane];
                worst_work[dynamic_mode][side] = work[lane];
                worst_wait[dynamic_mode][side] = waits[lane];
            end
        end
    endtask

    // 依 ID 順序送完 tasks[]，經過真的排程器和仲裁器
    // stall = 1 時下游隨機擋，最多連續 7 拍，中間另外整整停 32 拍
    task automatic run_frame(input string name, input integer count, input integer limit,
                             input integer mode, input integer stall);
        integer next, blocked, long_stall, deadline;
        reg     accepted;
        begin_frame(name, count, limit, mode);
        next       = 0;
        blocked    = 0;
        long_stall = stall ? 32 : 0;
        deadline   = 1024 + count * (32 * (limit + 1) + 128);
        task_data  = tasks[0];
        task_valid = 1;
        while (returned < count) begin
            if (long_stall > 0 && returned >= count / 2) begin
                sink_ready = 0;
                long_stall = long_stall - 1;
            end else begin
                sink_ready = !stall || ($random % 4 == 0) || (blocked == 7);
                blocked    = sink_ready ? 0 : blocked + 1;
            end
            @(posedge clk);
            accepted = task_valid && task_ready;
            @(negedge clk);
            if (accepted) begin
                next = next + 1;
                if (next < count) task_data = tasks[next];
                else task_valid = 0;
            end
            if (cycle > deadline) fail(0, "frame timeout");
        end
        finish_frame();
    endtask

    // ==================== 定向案例 ====================
    // 每顆核心在同一拍拿到同一個座標，所以一定同一拍算完
    // ID 和核心編號故意相反，這樣把兩者弄混就會被發現
    task automatic issue_all;
        integer i;
        direct = 1;
        for (i = 0; i < N; i = i + 1) begin
            direct_data[80*i+:80] = tasks[N-1-i];
            direct_valid[i]       = 1;
        end
        @(negedge clk);
        direct_valid = 0;
        direct_data  = ~direct_data;  // 接單後弄髒輸入
        while (lane_valid !== {N{1'b1}}) begin
            if (lane_valid !== 0) fail(0, "lanes did not finish together");
            if (cycle > 1000) fail(0, "timeout");
            @(negedge clk);
        end
    endtask

    task automatic same_point_tasks(input integer count);
        integer i;
        for (i = 0; i < count; i = i + 1) begin
            // I8.1 的 round。高低位元都用到，丟掉任何一邊答案就會變
            tasks[i]   = {i[31:0], 48'hE9C28F0051EB};
            results[i] = {i[31:0], 16'd46};
        end
    endtask

    // 1. TB 直接控制 ready，每顆核心等不同拍數，互相不能影響
    task automatic different_waits;
        integer hold[0:3];
        integer i, t;
        hold[0] = 0;
        hold[1] = 32;
        hold[2] = 5;
        hold[3] = 1;
        same_point_tasks(N + 1);
        begin_frame("waits", N + 1, 64, 0);
        manual = 1;
        issue_all();
        // lane 0 不用等，馬上再接一個任務，這時其他核心手上都還拿著結果
        direct_data[79:0] = tasks[N];
        for (t = 0; t <= 32 || returned < pixels; t = t + 1) begin
            for (i = 0; i < N; i = i + 1) manual_ready[i] = (t >= hold[i]);
            direct_valid[0] = (t == 1);
            @(negedge clk);
            if (cycle > 1000) fail(0, "timeout");
        end
        manual_ready = 0;
        direct_valid = 0;
        finish_frame();
        for (i = 0; i < N; i = i + 1)
            if (waits[i] != hold[i] || jobs[i] != (i == 0 ? 2 : 1))
                fail(i, $sformatf("waited %0d cycles, expected %0d", waits[i], hold[i]));
        manual = 0;
        direct = 0;
    endtask

    // 2. 真仲裁器。先讓 lane 0 單獨交一筆，輪替指標就會移到 lane 1
    //    之後 N 顆同時完成，必須從 lane 1 開始依序交出，出口先停 stall 拍
    task automatic arbiter_order(input integer stall);
        integer i, turn;
        same_point_tasks(N + 1);
        begin_frame(stall ? "arb_stall" : "arb_order", N + 1, 64, 0);
        direct            = 1;
        sink_ready        = 1;
        direct_data[79:0] = tasks[N];
        direct_valid[0]   = 1;
        @(negedge clk);
        direct_valid = 0;
        while (returned < 1) @(negedge clk);
        sink_ready = (stall == 0);
        issue_all();
        repeat (stall) @(negedge clk);
        sink_ready = 1;
        while (returned < pixels) @(negedge clk);
        finish_frame();
        for (i = 0; i < N; i = i + 1) begin
            turn = (i - 1 + N) % N;
            if (waits[i] != stall + turn)
                fail(i, $sformatf("waited %0d cycles, expected %0d", waits[i], stall + turn));
        end
        direct = 0;
    endtask

    // 3. grid12 兩種排程。答案相同，出口停頓也不能改變它
    task automatic load_grid12;
        reg [0:12*4-1] answers;
        integer        i;
        answers = 48'h138288831382;  // 規格 I8.1
        for (i = 0; i < 12; i = i + 1) begin
            tasks[i][79:48]   = i;
            tasks[i][47:24]   = (i % 4 - 2) * S;
            tasks[i][23:0]    = (i / 4 - 1) * S;
            results[i][47:16] = i;
            results[i][15:0]  = answers[4*i+:4];
        end
    endtask

    // ==================== 讀 D 的圖 ====================
    string vectors;

    task automatic file_frame(input string name, input integer count, input integer limit,
                              input integer mode);
        integer i;
        string  path;
        for (i = 0; i < count; i = i + 1) begin
            tasks[i]   = 80'bx;
            results[i] = 48'bx;
        end
        path = $sformatf("%s/t2/%s/task.hex", vectors, name);
        $readmemh(path, tasks, 0, count - 1);
        path = $sformatf("%s/t2/%s/result.hex", vectors, name);
        $readmemh(path, results, 0, count - 1);
        if (^tasks[count-1] === 1'bx || ^results[count-1] === 1'bx)
            $fatal(1, "FAIL cannot read %s", path);
        run_frame(name, count, limit, mode, 0);
    endtask

    task automatic one_point(input string name, input [23:0] cx, input [15:0] answer);
        tasks[0]   = {32'd0, cx, 24'd0};
        results[0] = {32'd0, answer};
        run_frame(name, 1, 8, 0, 0);
    endtask

    task automatic report_slowest;
        integer mode, work_gap, wait_gap;
        string  label, cause;
        for (mode = 0; mode <= 1; mode = mode + 1)
            if (worst_gap[mode] > 0) begin
                work_gap = worst_work[mode][0] - worst_work[mode][1];
                wait_gap = worst_wait[mode][0] - worst_wait[mode][1];
                label    = "static";
                if (mode == 1) label = "dynamic";
                cause = "compute";
                if (wait_gap > work_gap) cause = "output stall";
                $display("SLOWEST %s frame=%0d: lane %0d jobs=%0d work=%0d wait=%0d, lane %0d jobs=%0d work=%0d wait=%0d -> %s",
                         label, worst_frame[mode], worst_slow[mode],
                         worst_jobs[mode][0], worst_work[mode][0], worst_wait[mode][0],
                         worst_fast[mode], worst_jobs[mode][1], worst_work[mode][1],
                         worst_wait[mode][1], cause);
            end
        $display("CONFLICT cycles=%0d, all %0d lanes valid=%0d, longest wait=%0d", conflicts, N,
                 all_valid, max_wait);
    endtask

    // ==================== 主流程 ====================
    integer i, mode, seed, expected;
    reg [63:0] schedule[0:99];
    string path;

    initial begin
        for (i = 0; i < N; i = i + 1) begin
            lane_id[i]      = -1;
            accept_cycle[i] = 0;
            valid_cycle[i]  = 0;
            held[i]         = 0;
        end
        worst_gap[0] = 0;
        worst_gap[1] = 0;
        if (!$value$plusargs("WATCH=%d", watch)) watch = -1;

        repeat (3) @(negedge clk);
        rst_n = 1;

        if (!$value$plusargs("VECTORS=%s", vectors)) begin
            different_waits();
            arbiter_order(0);
            arbiter_order(32);
            // 前三個案例跳過排程器，這裡補上經過排程器的細座標。grid12 都是整數座標，
            // 低位元在排程器弄丟也看不出來
            same_point_tasks(8);
            run_frame("round", 8, 64, 0, 0);
            run_frame("round", 8, 64, 1, 0);
            load_grid12();
            for (mode = 0; mode <= 1; mode = mode + 1) begin
                run_frame("grid12", 12, 8, mode, 0);
                run_frame("grid12_st", 12, 8, mode, 1);
            end
            report_slowest();
            expected = 3 * (N + 1) + 2 * 8 + 4 * 12;
            if (total != expected) fail(0, "wrong total");
            if (N > 1 && (all_valid == 0 || max_wait < 32)) fail(0, "scenario not triggered");
            $display("PASS suite=b case=B-T6 seed=N/A expected=%0d observed=%0d errors=0 N=%0d",
                     expected, total, N);
        end else begin
            one_point("plus1", 24'h100000, 3);
            one_point("equal", 24'hE00000, 8);
            if ($value$plusargs("LONG_SEED=%d", seed)) begin
                path = $sformatf("%s/%0d.hex", vectors, seed);
                $readmemh(path, schedule);
                for (i = 0; i < 100; i = i + 1)
                    file_frame($sformatf("s%0d_%0d", seed, i), 221, schedule[i][15:0], i % 2);
                expected = 2 + 100 * 221;
            end else begin
                for (mode = 0; mode <= 1; mode = mode + 1) begin
                    file_frame("grid12", 12, 8, mode);
                    file_frame("1x9", 9, 8, mode);
                    file_frame("7x1", 7, 8, mode);
                    file_frame("17x13", 221, 16, mode);
                    file_frame("256x256", 65536, 8, mode);
                    file_frame("1x1", 1, 8, mode);
                end
                file_frame("grid12", 12, 8, 1);
                file_frame("grid12", 12, 8, 0);
                expected = 131598;
                seed     = 0;
            end
            report_slowest();
            if (total != expected) fail(0, "wrong total");
            if (seed != 0)
                $display("PASS suite=b case=B-T6-long seed=%0d expected=%0d observed=%0d errors=0 N=%0d",
                         seed, expected, total, N);
            else
                $display("PASS suite=b case=B-T6-frames seed=N/A expected=%0d observed=%0d errors=0 N=%0d",
                         expected, total, N);
        end
        $finish;
    end

endmodule
