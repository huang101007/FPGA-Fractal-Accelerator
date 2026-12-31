`timescale 1ns/1ps

module tb_task_scheduler #(parameter integer N = 4);

    // ==================== 測試訊號與變數 ====================

    // 固定測試封包：Pixel ID (32 bits)、X (24 bits)、Y (24 bits)
    localparam [79:0] T1 = 80'h00000004_F12345_06789A;

    // Testbench 主動控制的 DUT 輸入訊號
    bit clk, rst_n, start, dynamic_mode, task_valid;
    bit [79:0] task_data;
    bit [N-1:0] core_task_ready;

    // DUT 輸出訊號，由 Testbench 接收與驗證
    wire task_ready;
    wire [N-1:0] core_task_valid;
    wire [80*N-1:0] core_task_data;

    // 測試統計：週期數、成功傳輸總數、各 Core 接收數量
    integer cycle, received;
    integer lane_count [0:N-1];
    integer expected_ptr, accepted;
    logic [79:0] single_trace [0:11];

    // 儲存目前測試名稱，最多 10 個 ASCII 字元
    logic [8*10-1:0] test_name;

    // use_stubs=0 由 tick 逐拍指定輸入，切為 1 後改由 Source 和各 Core 自行握手。
    bit use_stubs;
    integer seed, frame, completed, trace_fd;
    bit [31:0] job_count;
    wire src_valid;
    wire [79:0] src_data;
    wire [N-1:0] idle, result_valid, sink_ready;
    wire [80*N-1:0] results;
    wire in_valid = use_stubs ? src_valid : task_valid;
    wire [79:0] in_data = use_stubs ? src_data : task_data;
    wire [N-1:0] ready_in = use_stubs ? idle : core_task_ready;
    wire [N-1:0] fire = core_task_valid & ready_in;
    wire stub_reset_n = rst_n && use_stubs;
    task_scheduler #(.NUM_CORES(N)) dut (
        .task_valid(in_valid), .task_data(in_data), .core_task_ready(ready_in), .*
    );
    stub_task_source source (
        .clk(clk), .rst_n(stub_reset_n), .start(start), .ready(task_ready),
        .count(job_count), .valid(src_valid), .data(src_data)
    );
    stub_sink #(.N(N)) sink (
        .clk(clk), .rst_n(stub_reset_n), .start(start), .seed(seed), .ready(sink_ready)
    );
    for (genvar i = 0; i < N; i++) begin : cores
        stub_variable_core core (
            .clk(clk), .rst_n(stub_reset_n), .task_valid(core_task_valid[i]),
            .task_data(core_task_data[80*i +: 80]), .task_ready(idle[i]),
            .result_valid(result_valid[i]), .result_ready(sink_ready[i]),
            .result_data(results[80*i +: 80])
        );
    end

    always #5 clk = ~clk;

    // ==================== 錯誤處理 ====================

    // 測試失敗時，印出當下的訊號與測試資訊
    task automatic fail(input string reason);

        $display("FAIL suite=a spec=RC1-v3 case=%0s seed=%0d N=%0d mode=%b frame=%0d cycle=%0d ID=%0d issued=%0d completed=%0d fifo=N/A valid/ready=%b/%b lanes=%b/%b %s",
                 test_name, seed, N, dynamic_mode, frame, cycle, in_data[79:48], received,
                 completed, in_valid, task_ready, core_task_valid, ready_in, reason);

        // 印出重播測試的指令，並強制終止模擬
        $fatal(1, "pointer_before=%0d pointer_now=%0d grant=%b fire=%b Replay: xsim sched%0d -R",
               expected_ptr, dut.rr_ptr, core_task_valid, fire, N);
    endtask

    // ==================== 單週期驗證 ====================

    // 每次呼叫 tick()，提供 Ready 訊號並驗證一個時脈週期
    // 輸入訊號於下降沿修改，握手結果於上升沿取樣
    // expected_valid 是選中的 lane，expected_fire 是當拍實際能接收的 lane。

    task automatic tick(
        input logic [N-1:0] ready_mask,
        input logic [N-1:0] expected_valid,
        input logic [N-1:0] expected_fire,
        input logic [79:0] expected_data
    );

        // 模擬各 Core 的可用狀態
        core_task_ready = ready_mask;

        // 等待上升沿，檢查此時的同步握手結果
        @(posedge clk);
        cycle++;
        if (dut.rr_ptr !== expected_ptr) fail("pointer before edge");
        if (start) expected_ptr = 0;
        if (task_valid && task_ready) accepted++;

        // 檢查：
        // 1. 是否選擇正確的 Core
        // 2. 是否由正確的 Core 完成握手
        // 3. Scheduler 是否正確回傳 Ready
        // 4. 上下游的任務傳輸是否一致
        // 5. 是否最多只有一顆 Core 接收任務
        // 使用 !== 避免未知狀態 X、Z 被忽略

        if (core_task_valid !== expected_valid || fire !== expected_fire || task_ready !== (|expected_fire) ||
            (task_valid && task_ready) !== (|expected_fire) || !$onehot0(fire))
            fail($sformatf(
                "expected lane mask=%b fire=%b actual fire=%b",
                expected_valid, expected_fire, fire
            ));

        // 逐一檢查每顆 Core
        for (int i = 0; i < N; i++) begin
            // 記錄該 Core 成功接收的任務數量
            if (fire[i]) lane_count[i]++;
            if (dynamic_mode && expected_fire[i]) expected_ptr = (i+1) % N;
            if (N == 1 && fire[i] && test_name == "static")
                single_trace[received] = core_task_data[79:0];
            if (N == 1 && fire[i] && test_name == "single_dyn" &&
                single_trace[received] !== core_task_data[79:0])
                fail("single-core accepted packet differs by mode");

            // 擷取第 i 顆 Core 的 80-bit 資料
            // 即使尚未完成握手，只要 Valid 為 1，資料就必須正確
            if (expected_valid[i] &&
                core_task_data[80*i +: 80] !== expected_data)
                fail($sformatf(
                    "lane=%0d expected=%h actual=%h",
                    i, expected_data,
                    core_task_data[80*i +: 80]
                ));
        end

        // 若有任意一顆 Core 完成握手，增加總傳輸數量
        if (|fire) received++;
        if (accepted != received) fail("input/lane count mismatch");

        // 等待下降沿，讓呼叫者可以安全修改下一週期的輸入
        @(negedge clk);
        if (dut.rr_ptr !== expected_ptr) fail("pointer after edge");
    endtask

    // ==================== 初始化測試環境 ====================

    task automatic restart(input bit mode);

        // 清除 Testbench 的統計數據
        cycle = 0;
        frame++;
        completed = 0;
        received = 0;
        expected_ptr = 0;
        accepted = 0;

        for (int i = 0; i < N; i++)
            lane_count[i] = 0;

        // 初始化 DUT 輸入，進入 Active-Low Reset
        rst_n = 0;
        start = 0;
        dynamic_mode = 0;
        task_valid = 0;
        task_data = 0;
        core_task_ready = 0;

        // 維持 Reset 並等待兩個時脈上升沿
        repeat (2) @(posedge clk);

        // 確認 Reset 期間沒有任務分配
        if (task_ready !== 0 || core_task_valid !== '0)
            fail("reset outputs");

        // 在下降沿解除 Reset，設定排程模式
        @(negedge clk);
        rst_n = 1;
        dynamic_mode = mode;

        // 產生一個週期的 Start Pulse
        // 初始化期間預期不發送任何任務
        start = 1;
        tick('1, '0, '0, '0);
        start = 0;
    endtask

    // ==================== 靜態與動態排程比較 ====================

    task automatic run_t1(input bit mode);

        // 根據排程模式設定測試名稱
        test_name = mode ? "T1_dynamic" : "T1_static";

        restart(mode);

        // 建立 Pixel ID = 4 的固定測試任務
        task_data = {32'd4, 24'hF12345, 24'h06789A};
        task_valid = 1;

        // tick 參數順序：
        // Ready Mask、Expected Valid、Expected Fire、Expected Data

        if (mode) begin
            // 動態排程：只有 Core 2 空閒
            // 預期直接將任務分配給 Core 2
            tick(4'b0100, 4'b0100, 4'b0100, T1);
        end else begin
            // 靜態排程：4 % 4 = 0，只能分配給 Core 0
            // 前三個週期 Core 0 忙碌，即使 Core 2 空閒也必須等待
            repeat (3)
                tick(4'b0100, 4'b0001, 4'b0000, T1);

            // 第四個週期 Core 0 可用，完成任務傳輸
            tick(4'b0101, 4'b0001, 4'b0001, T1);
        end

        // 停止提供任務，確認不會發生額外的傳輸
        task_valid = 0;
        repeat (2) tick('1, '0, '0, '0);

        // 整個測試只能成功傳輸一筆任務
        if (received != 1)
            fail("expected exactly one transfer");

        $display(
            "PASS suite=a case=%0s seed=N/A expected=1 observed=%0d errors=0",
            test_name, received
        );
    endtask

    // ==================== 完整靜態排程測試 ====================

    task automatic run_sequence(input bit single_dynamic);

        // 預期的 Core 選擇遮罩（One-Hot Mask）
        logic [N-1:0] target;

        // 本次測試的 80-bit 任務封包
        logic [79:0] packet;

        test_name = single_dynamic ? "single_dyn" : "static";
        restart(single_dynamic);

        // 閒置測試：所有 Core 都 Ready，但上游沒有任務
        tick('1, '0, '0, '0);

        // 依序發送 12 筆任務，Pixel ID 為 0~11
        for (int id = 0; id < 12; id++) begin
            // Independent Oracle（獨立驗證基準）
            // 對 2 的次方取餘數，等效於使用 Bitwise AND
            // id & (N-1) 等效於 id % N
            target = 1 << (id & (N-1));

            // 產生不同 ID 與座標，避免資料錯誤未被發現
            packet = {
                id[31:0],
                24'hF00000 + id[23:0],
                24'h012345 - id[23:0]
            };

            // 提供有效任務給 Scheduler
            task_valid = 1;
            task_data = packet;

            // 在 Pixel ID = 4 時，刻意製造 Backpressure
            // 確認目標 Core 忙碌時不會錯誤分配或遺失任務
            if (id == 4) begin
                repeat (2) begin
                    tick('0, single_dynamic ? '0 : target, '0, packet);
                    tick(~target, single_dynamic ? '0 : target, '0, packet);
                end
            end

            // 所有 Core 都可用，只有目標 Core 應完成握手
            tick('1, target, target, packet);

            // 檢查目前成功傳輸的累計任務數
            if (received != id+1)
                fail("incorrect running count");
        end

        // 停止發送任務，確認沒有多餘的傳輸
        task_valid = 0;
        repeat (2) tick('1, '0, '0, '0);

        // 驗證 12 筆任務是否平均分配至所有 Core
        for (int i = 0; i < N; i++) begin
            if (lane_count[i] != 12/N)
                fail($sformatf(
                    "lane=%0d expected=%0d actual=%0d",
                    i, 12/N, lane_count[i]
                ));

            $display(
                "N=%0d lane=%0d received=%0d",
                N, i, lane_count[i]
            );
        end

        if (single_dynamic)
            $display("PASS suite=a case=single_dyn seed=N/A expected=12 observed=%0d errors=0", received);
        else $display(
            "PASS suite=a case=static%0d seed=N/A expected=12 observed=%0d errors=0",
            N, received
        );
    endtask

    task automatic run_rr;
        logic [N-1:0] target;
        test_name = "roundrobin";
        restart(1);
        task_valid = 1;
        for (int k = 0; k < 8; k++) begin
            task_data = {32'd31 - k, 48'h010203_fedcba};
            target = 1 << (k % N);
            tick('1, target, target, task_data);
            $display("RR N=%0d step=%0d winner=%0d", N, k, k%N);
        end
        target = 1 << (N-1);
        task_data = T1;
        tick(target, target, target, T1);
        task_data = T1 + 1;
        repeat (3) tick('0, '0, '0, task_data);
        tick('1, 1, 1, task_data);
        task_valid = 0;
        tick('1, '0, '0, '0);
        // Idle 與 Stall 應保留搜尋起點。接著只送 Start，確認下一幀從 lane 0 開始。
        task_valid = 1;
        task_data = T1 + 2;
        tick('0, '0, '0, task_data);
        target = 1 << (1 % N);
        tick('1, target, target, task_data);
        task_data = T1 + 3;
        tick(1, 1, 1, task_data);
        task_valid = 0;
        start = 1;
        tick('1, '0, '0, '0);
        start = 0;
        task_valid = 1;
        task_data = T1;
        tick('1, 1, 1, T1);
        task_valid = 0;
        repeat (2) tick('1, '0, '0, '0);
        if (received != 13) fail("RR count");
        $display("PASS suite=a case=rr%0d seed=N/A expected=13 observed=%0d errors=0", N, received);
    endtask

    // Reference Model 自行推算每個 Core 的狀態，避免拿 DUT 的輸出當作預期值。
    // owner=-1 表示空閒，due 是最早可交付的週期，gap 記錄連續停頓拍數。
    integer due [0:N-1], owner [0:N-1], gap [0:N-1];
    bit [4095:0] seen;
    bit all_busy, high_only, wrapped;
    bit [N-1:0] used;
    integer stopped;

    function automatic [79:0] packet_for(input integer id);
        packet_for = {id[31:0], 12'hF00, id[11:0], 24'h012345 - id[23:0]};
    endfunction

    // 每次呼叫對應一個上升沿。先比對當拍訊號，再更新模型，最後在下降沿核對指標。
    task automatic model_step;
        logic [N-1:0] free_mask, want_valid, want_fire;
        integer winner, id, pointer_before, latency;
        @(posedge clk);
        cycle++;
        pointer_before = expected_ptr;
        free_mask = '0;
        for (int i = 0; i < N; i++) free_mask[i] = (owner[i] == -1);

        // 先找繞回時的候選者，再優先選擇從 expected_ptr 起算的可用 lane。
        // 兩次都從高往低掃描，最後留下的就是範圍內編號最小的空閒 lane。
        winner = -1;
        want_valid = '0;
        if (received < job_count) begin
            if (!dynamic_mode) winner = received % N;
            else begin
                for (int i = N-1; i >= 0; i--)
                    if (free_mask[i]) winner = i;
                for (int i = N-1; i >= expected_ptr; i--)
                    if (free_mask[i]) winner = i;
            end
            if (winner >= 0) want_valid[winner] = 1;
            if (free_mask == 0) all_busy = 1;
            if (free_mask == (1 << (N-1))) high_only = 1;
        end
        want_fire = want_valid & free_mask;
        $fdisplay(trace_fd, "%0d %0d %b %0d %0d %b %h %b %b %b %0d %0d %b %b %b",
                  frame, seed, dynamic_mode, cycle, received, src_valid, src_data,
                  sink_ready, result_valid, idle, pointer_before, winner, want_fire,
                  core_task_valid, fire);
        if (cycle > job_count * 32 + 128) fail("frame timeout");
        if (idle !== free_mask || dut.rr_ptr !== pointer_before)
            fail($sformatf("expected idle=%b pointer=%0d", free_mask, pointer_before));
        if (src_valid !== (received < job_count) ||
            (src_valid && src_data !== packet_for(received)))
            fail($sformatf("expected source=%h actual=%h", packet_for(received), src_data));
        if (core_task_valid !== want_valid || task_ready !== (|want_fire) ||
            fire !== want_fire || !$onehot0(fire) ||
            (src_valid && task_ready) !== (|fire))
            fail($sformatf("expected lane=%0d valid=%b fire=%b actual=%b", winner, want_valid, want_fire, fire));
        if (cycle >= 65 && cycle <= 96) begin
            if (sink_ready !== '0) fail("expected 32-cycle stop");
            stopped++;
        end
        for (int i = 0; i < N; i++) begin
            if (sink_ready[i] || (cycle >= 65 && cycle <= 96)) gap[i] = 0;
            else gap[i]++;
            if (gap[i] >= 8) fail("random stall exceeded bound");
            id = owner[i];
            if (result_valid[i] !== (id >= 0 && cycle >= due[i]))
                fail($sformatf("lane=%0d owner=%0d due=%0d", i, id, due[i]));
            if (result_valid[i]) begin
                if (results[80*i +: 80] !== packet_for(id))
                    fail($sformatf("lane=%0d expected=%h actual=%h", i, packet_for(id), results[80*i +: 80]));
                if (sink_ready[i]) begin
                    if (id >= received || seen[id]) fail("unissued or duplicate result");
                    seen[id] = 1;
                    completed++;
                    owner[i] = -1;
                end
            end
            if (want_valid[i] && core_task_data[80*i +: 80] !== packet_for(received))
                fail($sformatf("lane=%0d expected=%h actual=%h", i, packet_for(received), core_task_data[80*i +: 80]));
        end
        if (src_valid && task_ready) accepted++;
        if (|want_fire) begin
            used[winner] = 1;
            owner[winner] = received;
            // 偶數 ID 依除以 4 的餘數等待 9 或 5 拍，奇數等待 1 拍。
            // 接單當拍只載入倒數器，歸零後的下一個上升沿才可能交付。
            if (received % 2 != 0)
                latency = 1;
            else if (received % 4 != 0)
                latency = 5;
            else
                latency = 9;
            due[winner] = cycle + latency + 1;
            if (dynamic_mode) begin
                expected_ptr = (winner + 1) % N;
                if (expected_ptr == 0) wrapped = 1;
            end
            received++;
        end
        if (accepted != received) fail("input/lane count mismatch");
        @(negedge clk);
        if (dut.rr_ptr !== expected_ptr)
            fail($sformatf("pointer_before=%0d expected_after=%0d winner=%0d", pointer_before, expected_ptr, winner));
    endtask

    task automatic stub_frame(input bit mode, input integer count, input bit abort_run);
        job_count = count;
        if (abort_run)
            test_name = "abort";
        else if (count == 8)
            test_name = "short";
        else
            test_name = "stress";
        restart(mode);
        cycle = 0;
        seen = '0;
        used = '0;
        all_busy = 0;
        high_only = 0;
        wrapped = 0;
        stopped = 0;
        for (int i = 0; i < N; i++) begin
            owner[i] = -1;
            due[i] = 0;
            gap[i] = 0;
        end
        if (abort_run) begin
            // 刻意在 ID 0 尚未交付時中止。下一幀用 seen 檢查是否殘留舊結果。
            model_step();
            if (received != 1 || completed != 0) fail("expected one pending job");
            rst_n = 0;
            $display("ABORT N=%0d mode=%b seed=%0d issued=1 completed=0 discarded=1", N, mode, seed);
        end else begin
            while (completed < count) model_step();
            repeat (8) model_step();
            if (received != count || completed != count || idle !== '1) fail("drain count");
            for (int j = 0; j < count; j++)
                if (!seen[j]) fail($sformatf("missing ID=%0d", j));
            if (count == 4096 && (!all_busy || !high_only || used != '1 ||
                                  (mode && !wrapped) || stopped != 32))
                fail($sformatf("coverage busy=%b high=%b lanes=%b wrap=%b stop=%0d",
                               all_busy, high_only, used, wrapped, stopped));
            $display("PASS suite=a case=stub_%0s_N%0d_mode%0d seed=%0d expected=%0d observed=%0d errors=0",
                     test_name, N, mode, seed, count, completed);
        end
    endtask

    task automatic run_stubs;
        use_stubs = 1;
        trace_fd = $fopen($sformatf("stimulus%0d.txt", N), "w");
        if (!trace_fd) fail("cannot open trace");
        $fdisplay(trace_fd, "frame seed mode cycle issued valid data sink_ready result_valid idle ptr winner expected_fire grant fire");
        seed = 7;
        stub_frame(0, 8, 0);
        stub_frame(1, 8, 0);
        for (int s = 0; s < 3; s++) begin
            case (s)
                0: seed = 7;
                1: seed = 42;
                2: seed = 2026;
            endcase
            for (int m = 0; m < 2; m++) begin
                stub_frame(m, 4096, 1);
                stub_frame(m, 4096, 0);
            end
        end
        $fclose(trace_fd);
    endtask

    // ==================== Watchdog ====================

    // model_step 另有較短的單幀期限，這裡涵蓋整個測試流程。
    initial begin
        repeat (1000000) @(posedge clk);
        fail("watchdog timeout");
    end

    // ==================== 主測試流程 ====================

    initial begin
        frame = 0;
        seed = 0;
        // 用四顆 Core 比較同一筆任務在兩種排程模式下的派工結果。
        if (N == 4) begin
            // 執行靜態排程阻塞測試
            run_t1(0);

            run_t1(1);
        end

        // 執行完整靜態排程測試（支援 1、2、4 Cores）
        run_sequence(0);
        if (N == 1) run_sequence(1);
        run_rr();
        run_stubs();

        // 所有測試通過，正常結束模擬
        $finish;
    end

endmodule
