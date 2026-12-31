`timescale 1ns/1ps
module tb_render_ctrl;
    localparam N = 2;
    bit clk, rst_n, start, task_valid, task_ready, fifo_full, head_valid, head_ready;
    bit [31:0] total_pixels;
    bit [N-1:0] core_task_valid, core_task_ready, core_computing;
    bit [N-1:0] core_result_valid, core_result_ready;
    wire busy, done, all_issued;
    wire [31:0] issued_pixels, completed_pixels;
    wire [63:0] cycle_count, sched_stalls, fifo_full_cycles, out_stalls;
    wire [64*N-1:0] core_work_cycles, core_wait_cycles;
    wire [32*N-1:0] core_jobs;

    render_ctrl #(.NUM_CORES(N)) dut (.*);
    always #5 clk = ~clk;

    // Reference model：預期計數值、Core 與 FIFO 的任務紀錄
    int commits, frame;
     // 跨幀累計，Reset 中止的任務不算交付
    int t, sent, retired;
     // 本幀週期、已派工、已交付
    int stalls, full, blocked;
    int q;
     // FIFO 目前筆數
    int owner[0:1];
     // 每個 Core 持有的 ID，-1 表示空閒
    int queue_id[0:1];
     // index 0 為下一筆要送給 Sink 的 ID
    bit [2:0] seen;
    bit [127:0] work_ref, wait_ref;
    bit [63:0] jobs_ref;

    // 輸出錯誤資訊並終止模擬
    task automatic fail(input string why);
        $display("FAIL suite=a case=ctrl spec=RC1-v3 seed=N/A frame=%0d cycle=%0d ID=%0d lanes=%b/%b head=%b/%b fifo=%0d expected=%0d/%0d actual=%0d/%0d cycles=%0d %s",
                 frame, t, sent, core_task_valid, core_task_ready, head_valid, head_ready, q,
                 sent, retired, issued_pixels, completed_pixels, cycle_count, why);
        $fatal(1,"Replay: xsim ctrl -R");
    endtask

    // 比較 DUT 與 Reference Model，確認狀態及任務守恆
    task automatic check_state;
        int held;
        held = (owner[0] >= 0) + (owner[1] >= 0);
        if (issued_pixels !== sent || completed_pixels !== retired || cycle_count !== t ||
            sched_stalls !== stalls || fifo_full_cycles !== full || out_stalls !== blocked ||
            core_jobs !== jobs_ref || core_work_cycles !== work_ref || core_wait_cycles !== wait_ref)
            fail("counter mismatch");
        if (busy !== (rst_n && retired < total_pixels) ||
            done !== (rst_n && retired == total_pixels) ||
            all_issued !== (rst_n && sent == total_pixels)) fail("flags");
        // 尚未交付的任務只能在 Core 或 FIFO 其中一處，不能消失或重複。
        if (retired > sent || sent > total_pixels || sent - retired != held + q ||
            core_jobs[31:0] + core_jobs[63:32] != sent)
            fail("conservation");
        if (done) begin
            if (held + q != 0 || seen != ((1 << total_pixels) - 1))
                fail("incomplete drain");
            // 每拍只能處於接單、運算、等待或閒置之一，前三項總和不能超過總拍數。
            for (int i = 0; i < N; i++)
                if (core_work_cycles[64*i +: 64] + core_wait_cycles[64*i +: 64] +
                    core_jobs[32*i +: 32] > cycle_count)
                    fail("negative idle");
        end
    endtask

    // Reset 或 Start 新的一張影像，初始化 Reference Model
    task automatic boundary(input bit reset, input int pixels);
        rst_n = !reset;
        start = !reset;
        total_pixels = pixels;
        task_valid = 0;
        task_ready = 0;
        core_task_valid = 0;
        core_task_ready = reset ? 0 : '1;
        core_computing = 0;
        core_result_valid = 0;
        core_result_ready = 0;
        fifo_full = 0;
        head_valid = 0;
        head_ready = 0;
        if (!reset) frame++;
        sent = 0;
        retired = 0;
        t = 0;
        stalls = 0;
        full = 0;
        blocked = 0;
        q = 0;
        work_ref = 0;
        wait_ref = 0;
        jobs_ref = 0;
        seen = 0;
        owner[0] = -1;
        owner[1] = -1;
        repeat (reset ? 2 : 1) @(posedge clk);
        @(negedge clk);
        check_state();
        start = 0;
    endtask

    // 每列代表一拍。前四欄是兩個 Core 的 bit mask，最低位對應 Core 0。
    // Sink 只能取出上升沿前已在 FIFO 的資料，所以先處理 commit，再放入新結果。
    task automatic edge_row(input bit [1:0] request, computing, result_mask, push,
                            input bit sink_ready);
        int id;

        // 設定本週期的模擬輸入訊號
        core_task_valid = request;
        core_computing = computing;
        core_result_valid = result_mask;
        core_result_ready = push;
        core_task_ready = ~(computing | result_mask);
        task_valid = |request;
        task_ready = |(request & core_task_ready);
        fifo_full = (q == 2);
        head_valid = (q != 0);
        head_ready = sink_ready;

        @(posedge clk);
        t++;

        // 檢查測試事件是否合法
        if ((computing & result_mask) || !$onehot0(request) || !$onehot0(push) ||
            (push & ~result_mask) || ((|push) != ((|result_mask) && !fifo_full)))
            fail("illegal event table");

        for (int i = 0; i < N; i++) begin
            if ((owner[i]>=0) != (computing[i] || result_mask[i])) fail("core ownership");
            if (computing[i]) work_ref[64*i +: 64]++;
            if (result_mask[i] && !push[i]) wait_ref[64*i +: 64]++;
        end

        if (task_valid && !task_ready) stalls++;
        if (fifo_full) full++;
        if (head_valid && !sink_ready) blocked++;

        // Commit：從 FIFO 取出並記錄已交付的 Pixel ID
        if (head_valid && sink_ready) begin
            id = queue_id[0];
            if (id>=sent || seen[id]) fail("unexpected commit");
            seen[id] = 1;
            queue_id[0] = queue_id[1];
            q--;
            retired++;
            commits++;
        end

        for (int i = 0; i < N; i++) begin
            // Push：Core 結果進入 FIFO
            if (push[i]) begin
                queue_id[q] = owner[i];
                q++;
                owner[i] = -1;
            end

            // Issue：將新任務交給 Core
            if (request[i] && core_task_ready[i]) begin
                owner[i] = sent;
                sent++;
                jobs_ref[32*i +: 32]++;
            end
        end

        // 等待 DUT 完成暫存器更新後再檢查
        @(negedge clk);
        $display("frame=%0d E%0d issue=%b push=%b commit=%b q=%0d issued=%0d completed=%0d busy=%b all=%b done=%b",
            frame, t, task_valid && task_ready, push, head_valid && head_ready, q,
            issued_pixels, completed_pixels, busy, all_issued, done);
        check_state();
    endtask

    // 單像素渲染測試
    task automatic point_frame;
        boundary(0, 1);
        edge_row(1, 0, 0, 0, 1);
        edge_row(0, 1, 0, 0, 1);
        edge_row(0, 0, 1, 1, 1);
        edge_row(0, 0, 0, 0, 1);
        repeat (3) begin
            @(negedge clk);
            check_state();
        end
    endtask

    initial begin
        boundary(1, 0);
        point_frame();

        // 三像素測試：多核心、Stall、Backpressure
        boundary(0, 3);
        //        request work result push ready
        edge_row(1, 0, 0, 0, 1);
        edge_row(2, 1, 0, 0, 1);
        edge_row(1, 3, 0, 0, 1);
        edge_row(1, 0, 3, 1, 1);
        edge_row(1, 0, 2, 2, 1);
        // 舊結果出隊的同時，新結果入隊
        edge_row(0, 1, 0, 0, 0);
        edge_row(0, 0, 1, 1, 0);
        edge_row(0, 0, 0, 0, 1);
        repeat (5) edge_row(0, 0, 0, 0, 0);
        edge_row(0, 0, 0, 0, 1);

        // 驗證最終效能統計
        if (cycle_count != 14 || sched_stalls != 2 || fifo_full_cycles != 1 ||
            out_stalls != 7 || core_jobs != {32'd1, 32'd2} ||
            core_work_cycles != {64'd1, 64'd3} || core_wait_cycles != {64'd1, 64'd0})
            fail("P=3 summary");

        repeat (3) begin
            @(negedge clk);
            check_state();
        end

        // 渲染途中 Reset，再次執行單像素測試
        boundary(0, 3);
        edge_row(1, 0, 0, 0, 1);
        edge_row(2, 1, 0, 0, 1);
        boundary(1, 0);
        point_frame();

        if (commits != 5) fail("total commits");
        $display("PASS suite=a case=ctrl seed=N/A expected=5 observed=%0d errors=0", commits);
        $finish;
    end

    initial begin
        #5000;
        fail("timeout");
    end
endmodule
