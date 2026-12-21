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

    wire [N-1:0] fire = core_task_valid & core_task_ready;
    // 測試統計：週期數、成功傳輸總數、各 Core 接收數量
    integer cycle, received;
    integer lane_count [0:N-1];

    // 儲存目前測試名稱，最多 10 個 ASCII 字元
    logic [8*10-1:0] test_name;

    // 建立 DUT，並自動連接名稱相同的 Port
    task_scheduler #(.NUM_CORES(N)) dut (.*);

    always #5 clk = ~clk;


    // ==================== 錯誤處理 ====================

    // 測試失敗時，印出當下的訊號與測試資訊
    task automatic fail(input string reason);

        $display("FAIL suite=a spec=RC1-v3 case=%0s seed=N/A N=%0d frame=1 cycle=%0d ID=%0d issued=%0d completed=N/A fifo=N/A valid/ready=%b/%b lanes=%b/%b %s",
                 test_name, N, cycle, task_data[79:48], received, task_valid,
                 task_ready, core_task_valid, core_task_ready, reason);

        // 印出重播測試的指令，並強制終止模擬
        $fatal(1, "Replay: xsim static%0d -R", N);

    endtask


    // ==================== 單週期驗證 ====================

    // 每次呼叫 tick()，提供 Ready 訊號並驗證一個時脈週期
    // 輸入訊號於下降沿修改，握手結果於上升沿取樣
    // expected 系列參數為Expected Result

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

        // 檢查：
        // 1. 是否選擇正確的 Core
        // 2. 是否由正確的 Core 完成握手
        // 3. Scheduler 是否正確回傳 Ready
        // 4. 上下游的任務傳輸是否一致
        // 5. 是否最多只有一顆 Core 接收任務
        // 使用 !== 避免未知狀態 X、Z 被忽略

        if (core_task_valid !== expected_valid ||fire !== expected_fire ||task_ready !== (|expected_fire) ||
            (task_valid && task_ready) !== (|expected_fire) ||!$onehot0(fire))

            fail($sformatf(
                "expected lane mask=%b fire=%b actual fire=%b",
                expected_valid, expected_fire, fire
            ));

        // 逐一檢查每顆 Core
        for (int i = 0; i < N; i++) begin

            // 記錄該 Core 成功接收的任務數量
            if (fire[i]) lane_count[i]++;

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

        // 等待下降沿，讓呼叫者可以安全修改下一週期的輸入
        @(negedge clk);

    endtask


    // ==================== 初始化測試環境 ====================

    task automatic restart(input bit mode);

        // 清除 Testbench 的統計數據
        cycle = 0;
        received = 0;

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


    // ==================== T1：靜態與動態排程比較 ====================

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

    task automatic run_static;

        // 預期的 Core 選擇遮罩（One-Hot Mask）
        logic [N-1:0] target;

        // 本次測試的 80-bit 任務封包
        logic [79:0] packet;

        test_name = "static";
        restart(0);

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

                tick('0, target, '0, packet);      // 所有 Core 忙碌
                tick(~target, target, '0, packet); // 只有目標 Core 忙碌
                tick('0, target, '0, packet);
                tick(~target, target, '0, packet);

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

        $display(
            "PASS suite=a case=static%0d seed=N/A expected=12 observed=%0d errors=0",
            N, received
        );

    endtask


    // ==================== Watchdog 看門狗 ====================

    // 若模擬超過 5000 ns 仍未結束，強制報錯
    initial begin

        #5000;
        fail("watchdog timeout");

    end


    // ==================== 主測試流程 ====================

    initial begin

        // T1 使用固定的四核心測試情境
        if (N == 4) begin

            // 執行靜態排程阻塞測試
            run_t1(0);

            // 只有指定 DYNAMIC 模擬參數時才執行動態排程測試
            if ($test$plusargs("DYNAMIC"))
                run_t1(1);

        end

        // 執行完整靜態排程測試（支援 1、2、4 Cores）
        run_static();

        // 所有測試通過，正常結束模擬
        $finish;

    end

endmodule