`timescale 1ns/1ps
module tb_axi_lite_regs #(parameter integer N = 4);
    bit clk, rst_n;

    // AXI4-Lite 介面訊號
    bit [11:0] s_axi_awaddr, s_axi_araddr;
    bit [2:0] s_axi_awprot, s_axi_arprot;
    bit s_axi_awvalid, s_axi_wvalid, s_axi_bready, s_axi_arvalid, s_axi_rready;
    bit [31:0] s_axi_wdata;
    bit [3:0] s_axi_wstrb;
    wire s_axi_awready, s_axi_wready, s_axi_arready, s_axi_bvalid, s_axi_rvalid;
    wire [1:0] s_axi_bresp, s_axi_rresp;

    // 系統配置暫存器
    wire [31:0] s_axi_rdata, total_pixels;
    wire [15:0] width, height, max_iter;
    wire signed [23:0] x_min, y_min, x_step, y_step;
    wire dynamic_mode, start, soft_reset;

    // 系統狀態與效能統計
    bit busy, done, all_issued;
    bit [31:0] issued_pixels, completed_pixels;
    bit [63:0] cycle_count, sched_stalls, fifo_full_cycles, out_stalls;
    bit [64*N-1:0] core_work_cycles, core_wait_cycles;
    bit [32*N-1:0] core_jobs;

    // A-06 先用已知數值驗證 Register Map。A-07 將 integrated 設為 1，
    // 切換到 render_ctrl 的即時計數，兩階段共用同一個 AXI Master。
    bit integrated, stop_sink, stop_last, release_at_commit;
    wire c_busy, c_done, c_all;
    wire [31:0] c_issued, c_completed;
    wire [63:0] c_cycles, c_stalls, c_full, c_out;
    wire [64*N-1:0] c_work, c_wait;
    wire [32*N-1:0] c_jobs;
    axi_lite_regs #(.NUM_CORES(N)) dut (
        .busy(integrated ? c_busy : busy), .done(integrated ? c_done : done),
        .all_issued(integrated ? c_all : all_issued),
        .issued_pixels(integrated ? c_issued : issued_pixels),
        .completed_pixels(integrated ? c_completed : completed_pixels),
        .cycle_count(integrated ? c_cycles : cycle_count),
        .sched_stalls(integrated ? c_stalls : sched_stalls),
        .fifo_full_cycles(integrated ? c_full : fifo_full_cycles),
        .out_stalls(integrated ? c_out : out_stalls),
        .core_work_cycles(integrated ? c_work : core_work_cycles),
        .core_wait_cycles(integrated ? c_wait : core_wait_cycles),
        .core_jobs(integrated ? c_jobs : core_jobs), .*
    );

    // M2 用 Source、可變延遲 Core 和兩格 Queue 模擬資料路徑。
    // soft_reset 只清除資料路徑，AXI 仍須完成當前的 B Channel 回應。
    wire path_rst_n = integrated && rst_n && !soft_reset;
    wire task_valid, task_ready;
    wire [79:0] task_data;
    wire [N-1:0] core_task_valid, core_task_ready, core_result_valid;
    wire [N-1:0] core_computing = ~(core_task_ready | core_result_valid);
    wire [80*N-1:0] core_task_data, echoes;
    wire [N-1:0] core_result_ready;
    wire [N-1:0] lane_fire = core_task_valid & core_task_ready;
    wire [N-1:0] result_fire = core_result_valid & core_result_ready;
    wire [0:0] sink_ready;
    int q, head_id, tail_id;
    wire fifo_full = q == 2;
    wire head_valid = q != 0;
    wire last_pending = head_valid && c_completed+1 == total_pixels;
    // ET 測試刻意卡住最後一筆，讓它與另一個 START 的 write_commit 同拍。
    wire release_last = release_at_commit && dut.write_commit;
    wire sink_accepts = (stop_last && last_pending) ? release_last : sink_ready[0];
    wire head_ready = !stop_sink && sink_accepts;
    wire pop = head_valid && head_ready;
    wire push = |result_fire;

    stub_task_source source(.clk(clk), .rst_n(path_rst_n), .start(start),
        .count(total_pixels), .valid(task_valid), .ready(task_ready), .data(task_data));
    task_scheduler #(.NUM_CORES(N)) scheduler(.rst_n(path_rst_n), .*);
    for (genvar g = 0; g < N; g++) begin : lanes
        stub_variable_core core(.clk(clk), .rst_n(path_rst_n),
            .task_valid(core_task_valid[g]), .task_ready(core_task_ready[g]),
            .task_data(core_task_data[80*g +: 80]), .result_valid(core_result_valid[g]),
            .result_data(echoes[80*g +: 80]), .result_ready(core_result_ready[g]));
    end
    stub_sink #(.N(1)) sink(.clk(clk), .rst_n(path_rst_n), .start(start),
        .seed(32'd7), .ready(sink_ready));

    // x & (-x) 只保留最低的 1，例如 0110 會選出 0010。每拍最多接一筆。
    // 以拍前的 fifo_full 決定是否接受，即使同拍 pop 也不會對滿的 Queue 寫入。
    assign core_result_ready = fifo_full ? '0 : core_result_valid & (-core_result_valid);
    always @(posedge clk) begin
        if (!path_rst_n) q <= 0;
        else begin
            q <= q + push - pop;
            if (pop && q == 2) head_id <= tail_id;
            for (int i = 0; i < N; i++) begin
                if (result_fire[i]) begin
                    if (q == 0 || pop) head_id <= echoes[80*i+48 +: 32];
                    else tail_id <= echoes[80*i+48 +: 32];
                end
            end
        end
    end

    render_ctrl #(.NUM_CORES(N)) ctrl(
        .rst_n(path_rst_n), .busy(c_busy), .done(c_done), .all_issued(c_all),
        .issued_pixels(c_issued), .completed_pixels(c_completed), .cycle_count(c_cycles),
        .sched_stalls(c_stalls), .fifo_full_cycles(c_full), .out_stalls(c_out),
        .core_work_cycles(c_work), .core_wait_cycles(c_wait), .core_jobs(c_jobs), .*
    );
    int starts, soft_resets, collisions, finished, rejected, completed_checks;
    bit expect_start, expect_soft;
    bit [5:0] covered_errors;
    int issued_ref, retired_ref, pixels_ref, elapsed, stalls_ref, full_ref, out_ref;
    bit [64*N-1:0] work_ref, wait_ref;
    bit [32*N-1:0] jobs_ref;
    bit [65535:0] seen;
    bit [144:0] frozen;
    wire [144:0] config_bus = {width, height, max_iter, x_min, y_min, x_step, y_step, dynamic_mode};
    always #5 clk = ~clk;
    // 100 MHz Clock

    // 參考模型：預期值、可寫入位元遮罩、合法位址
    bit [31:0] expected [0:4095], writable [0:4095];
    bit mapped [0:4095];

    // 測試過程中的交易統計
    int cycles, writes, commits, responses, reads, snapshots, words, resets;
    localparam integer WORDS = N == 1 ? 28 : N == 2 ? 33 : 43;

    // 回報錯誤並終止模擬
    task automatic fail(input string why);
        $display("FAIL suite=a spec=RC1-v3 case=axi%0d seed=N/A frame=N/A cycle=%0d ID=N/A lane=N/A fifo=N/A issued=N/A completed=N/A AW=%h W=%h strobe=%h AR=%h valid/ready AW=%b/%b W=%b/%b B=%b/%b R=%b/%b %s",
            N, cycles, s_axi_awaddr, s_axi_wdata, s_axi_wstrb, s_axi_araddr,
            s_axi_awvalid, s_axi_awready, s_axi_wvalid, s_axi_wready, s_axi_bvalid, s_axi_bready,
            s_axi_rvalid, s_axi_rready, why);
        $display("frame=%0d write_commit=%b command=%h busy=%b start=%b soft=%b error=%0d pop=%b q=%0d issued=%0d completed=%0d",
            starts, dut.write_commit, dut.command, c_busy, start, soft_reset, dut.error_code, pop, q, c_issued, c_completed);
        $fatal(1,"Replay: xsim axi%0d -R",N);
    endtask

    // 每個 Clock 監控交易次數，防止重複寫入或回應
    always @(posedge clk) begin
        cycles++;
        if (rst_n) begin
            if (dut.write_commit) commits++;
            if (s_axi_bvalid && s_axi_bready) responses++;
            if (s_axi_rvalid && s_axi_rready) snapshots++;
            if (commits > writes || responses > commits || snapshots > reads)
                fail("unexpected commit or response");
        end
        if (cycles > 1500000) fail("watchdog");
    end

    // 重置 DUT，確認暫存器與 AXI 介面回到初始狀態
    task automatic reset_bus;
        rst_n = 0;
        resets++;
        repeat (2) @(negedge clk);
        if ({s_axi_awready, s_axi_wready, s_axi_arready, s_axi_bvalid, s_axi_rvalid,
             width, height, x_min, y_min, x_step, y_step, max_iter, dynamic_mode} !== '0)
            fail("reset state");

        for (int a = 16; a <= 44; a += 4) expected[a] = 0;

        rst_n = 1;
        @(negedge clk);
        if ({s_axi_awready, s_axi_wready, s_axi_arready} !== 3'b111)
            fail("not ready after reset");
    endtask

    // 接收讀取回應，並檢查 Backpressure 期間資料是否保持穩定
    task automatic take_read(input bit [31:0] value, input bit [1:0] resp, input int delay_cycles);
        repeat (delay_cycles+1) begin
            if (s_axi_rvalid !== 1 || s_axi_rresp !== resp || s_axi_rdata !== value || s_axi_arready !== 0)
                fail($sformatf("expected R=%h/%b actual=%h/%b", value,resp,s_axi_rdata,s_axi_rresp));

            if (delay_cycles != 0) issued_pixels++;

            if (delay_cycles > 0) begin
                delay_cycles--;
                @(negedge clk);
            end
        end

        // 完成 R Channel Handshake
        s_axi_rready = 1;
        @(negedge clk);
        s_axi_rready = 0;

        if (s_axi_rvalid !== 0 || snapshots != reads)
            fail("read response count");
    endtask

    // 發送讀取請求，並根據合法位址判斷預期回應
    task automatic read_word(input int a, input int hold_cycles);
        reads++;
        s_axi_araddr = a;
        s_axi_arvalid = 1;

        if (s_axi_arready !== 1) fail("AR blocked");

        @(negedge clk);
        s_axi_arvalid = 0;

        // OKAY = 0，SLVERR = 2
        take_read(expected[a], mapped[a] ? 0 : 2, hold_cycles);
    endtask

    // 分別傳送 AW 與 W，測試兩個 Channel 不同時抵達的情況
    // gap > 0：AW 先到；gap < 0：W 先到；gap = 0：同時抵達
    task automatic send_parts(input int a, input bit [31:0] value,
                              input bit [3:0] strobe, input int gap);
        s_axi_awaddr = a;
        s_axi_wdata = value;
        s_axi_wstrb = strobe;
        s_axi_awvalid = (gap >= 0);
        s_axi_wvalid = (gap <= 0);

        if ({s_axi_awready, s_axi_wready} !== 2'b11)
            fail("write channel blocked");

        repeat (gap < 0 ? -gap : gap) begin
            @(negedge clk);
            s_axi_awvalid = 0;
            s_axi_wvalid = 0;

            // AW 與 W 尚未配對，不應執行寫入或產生回應
            if (s_axi_bvalid !== 0 || dut.write_commit !== 0 ||
                s_axi_awready !== (gap < 0) || s_axi_wready !== (gap > 0))
                fail("unpaired AW/W");

            // 修改已完成 Handshake 的訊號，確認 DUT 有正確保存資料
            if (gap > 0) s_axi_awaddr = 12'hfff;
            else begin
                s_axi_wdata = ~value;
                s_axi_wstrb = 0;
            end
        end

        s_axi_awvalid = (gap <= 0);
        s_axi_wvalid = (gap >= 0);

        @(negedge clk);
        s_axi_awvalid = 0;
        s_axi_wvalid = 0;
        writes++;

        // 確認 AW/W 配對成功，且 CMD 遵守 WSTRB
        if (dut.write_commit !== 1 || s_axi_bvalid !== 0 ||
            dut.command !== ((a == 0 && strobe[0]) ? value[7:0] : 8'd0))
            fail("write pair or CMD mask");

        s_axi_awaddr = a;
        s_axi_wdata = value;
        s_axi_wstrb = strobe;
    endtask

    // 執行完整寫入交易，驗證寫入結果及 B Channel 回應
    task automatic write_word(input int a, input bit [31:0] value, input bit [3:0] strobe,
                              input int gap, input int hold_cycles, input bit collision);
        bit [1:0] resp;
        bit locked;
        bit [31:0] old;

        old = expected[a];
        resp = (a == 0 || writable[a] != 0) ? 0 : 2;
        send_parts(a, value, strobe, gap);
        locked = integrated && c_busy;

        // 測試同一週期讀寫相同位址
        if (collision) begin
            reads++;
            s_axi_araddr = a;
            s_axi_arvalid = 1;

            if (!s_axi_arready) fail("AR blocked on write commit");
        end

        @(negedge clk);
        s_axi_arvalid = 0;

        // 根據 WSTRB 更新參考模型中允許寫入的 Byte
        if (expect_soft)
            for (int offset = 16; offset <= 44; offset += 4) expected[offset] = 0;
        for (int j = 0; j < 4; j++)
            if (!locked && strobe[j] && writable[a] != 0)
                expected[a][8*j +: 8] = value[8*j +: 8];

        // 清除暫存器中不可寫入的位元
        if (writable[a] != 0) expected[a] &= writable[a];

        if (collision) take_read(old, 0, 0);

        // 模擬 B Channel Backpressure，確認回應穩定且不會重複寫入
        for (int k = 0; k <= hold_cycles; k++) begin
            if (s_axi_bvalid !== 1 || s_axi_bresp !== resp || dut.write_commit !== 0 ||
                commits != writes || s_axi_awready !== 0 || s_axi_wready !== 0)
                fail($sformatf("expected B=%b actual=%b commits=%0d writes=%0d",resp,s_axi_bresp,commits,writes));

            if (k < hold_cycles) @(negedge clk);
        end

        // 完成 B Channel Handshake
        s_axi_bready = 1;
        @(negedge clk);
        s_axi_bready = 0;

        if (s_axi_bvalid !== 0 || responses != writes)
            fail("write response count");

        // 確認 DUT 實際輸出與參考模型一致
        if ({width, height, x_min, y_min, x_step, y_step, max_iter, dynamic_mode} !==
            {expected[16][15:0], expected[20][15:0], expected[24][23:0], expected[28][23:0],
             expected[32][23:0], expected[36][23:0], expected[40][15:0], expected[44][0]} ||
             total_pixels !== expected[16]*expected[20])
            fail("configuration side effect");
    endtask

    // 初始化 Register Map 與參考模型
    task automatic init_table;
        int base;

        for (int a = 0; a <= 88; a += 4) mapped[a] = 1;

        // 設定各暫存器允許寫入的位元
        writable[16] = 'hffff;
        writable[20] = 'hffff;

        for (int a = 24; a <= 36; a += 4)
            writable[a] = 'hffffff;

        writable[40] = 'hffff;
        writable[44] = 1;

        expected[12] = 32'h00801800+N;
        expected[88] = 32'h4d420100;

        // 模擬系統狀態與已處理像素數量
        done = 1;
        all_issued = 1;
        expected[4] = 6;

        issued_pixels = 32'h12345678;
        completed_pixels = 32'h12345677;
        expected[48] = issued_pixels;
        expected[52] = completed_pixels;

        // 初始化 64-bit 效能計數器的測試資料
        for (int a = 56; a < 88; a += 4)
            expected[a] = 32'h8ace0000+a;

        cycle_count = {expected[60], expected[56]};
        sched_stalls = {expected[68], expected[64]};
        fifo_full_cycles = {expected[76], expected[72]};
        out_stalls = {expected[84], expected[80]};

        // 初始化每個 Core 專屬的效能統計暫存器
        for (int i = 0; i < N; i++) begin
            base = 256+32*i;

            for (int j = 0; j < 5; j++) begin
                mapped[base+4*j] = 1;
                expected[base+4*j] = 32'hba000000+base+j;
            end

            core_jobs[32*i +: 32] = expected[base];
            core_work_cycles[64*i +: 64] = {expected[base+8], expected[base+4]};
            core_wait_cycles[64*i +: 64] = {expected[base+16], expected[base+12]};
        end
    endtask

    // 上升沿先取樣 Handshake，用舊狀態更新 Reference Model。
    // #1 讓 DUT 的 nonblocking assignment 完成後，再核對同一拍的新狀態。
    always @(posedge clk) begin : frame_monitor
        integer held, sum;
        if (start !== (rst_n && dut.write_commit && expect_start) ||
            soft_reset !== (rst_n && dut.write_commit && expect_soft))
            fail("unexpected or missing command pulse");
        if (start) starts++;
        if (soft_reset) soft_resets++;
        if (integrated) begin
            if (rst_n && dut.write_commit && dut.addr == 0)
                $display("CMD cycle=%0d byte=%h busy=%b prior_error=%0d start=%b soft=%b pop=%b completed=%0d",
                         cycles, dut.command, c_busy, dut.error_code, start, soft_reset, pop, c_completed);
            if (!path_rst_n || start) begin
                pixels_ref = start ? total_pixels : 0;
                frozen = config_bus;
                elapsed = 0;
                issued_ref = 0;
                retired_ref = 0;
                stalls_ref = 0;
                full_ref = 0;
                out_ref = 0;
                jobs_ref = 0;
                work_ref = 0;
                wait_ref = 0;
                seen = '0;
            end else if (c_busy) begin
                elapsed++;
                if (elapsed > 128 + pixels_ref*20) fail("frame watchdog");
                if (config_bus !== frozen) fail("configuration changed while busy");
                if (!$onehot0(lane_fire) || !$onehot0(result_fire) ||
                    (task_valid && task_ready) !== (|lane_fire)) fail("handshake mismatch");
                if (task_valid && !task_ready) stalls_ref++;
                if (fifo_full) full_ref++;
                if (head_valid && !head_ready) out_ref++;
                for (int i = 0; i < N; i++) begin
                    if (core_computing[i]) work_ref[64*i +: 64]++;
                    if (core_result_valid[i] && !core_result_ready[i]) wait_ref[64*i +: 64]++;
                    if (lane_fire[i]) jobs_ref[32*i +: 32]++;
                end
                if (pop) begin
                    if (head_id<0 || head_id>=issued_ref || seen[head_id]) fail("unexpected result ID");
                    seen[head_id] = 1;
                    retired_ref++;
                    if (retired_ref == pixels_ref) begin
                        finished++;
                        if (release_at_commit) begin
                            if (!dut.write_commit || dut.command !== 1 || start || !c_all || c_done)
                                fail("ET did not coincide with rejected START");
                            collisions++;
                            $display("ET N=%0d cycle=%0d pre_busy=%b commit=%b start=%b issued=%0d completed_before=%0d",
                                     N, cycles, c_busy, dut.write_commit, start, c_issued, c_completed);
                        end
                    end
                end
                if (task_valid && task_ready) begin
                    if (task_data[79:48] !== issued_ref) fail("wrong source ID");
                    issued_ref++;
                end
            end
            #1;
            if (c_issued !== issued_ref || c_completed !== retired_ref || c_cycles !== elapsed ||
                c_stalls !== stalls_ref || c_out !== out_ref || c_full !== full_ref ||
                c_wait !== wait_ref || c_work !== work_ref || c_jobs !== jobs_ref)
                fail("I7 counter mismatch");
            if (c_busy !== (retired_ref < pixels_ref) || c_done !== (pixels_ref != 0 && retired_ref == pixels_ref) ||
                c_all !== (pixels_ref!=0 && issued_ref==pixels_ref)) fail("frame flags");
            if (rst_n && !expect_soft) begin
                // 所有已派工但未交付的 ID，必須仍在 Queue 或由某個 Core 持有。
                sum = 0;
                held = q;
                for (int i = 0; i < N; i++) begin
                    sum += c_jobs[32*i +: 32];
                    if (core_computing[i] || core_result_valid[i]) held++;
                    if (c_done && c_work[64*i +: 64]+c_wait[64*i +: 64]+c_jobs[32*i +: 32] > elapsed)
                        fail("negative idle");
                end
                if (sum != issued_ref || issued_ref > pixels_ref || issued_ref-retired_ref != held)
                    fail("I7 ownership");
            end
        end
    end

    task automatic check_read(input int a, input bit [31:0] value);
        expected[a] = value;
        read_word(a, 0);
    endtask

    task automatic check_error(input int code);
        check_read(8, code);
        covered_errors[code] = 1;
        $display("ERROR_CHECK N=%0d cycle=%0d code=%0d busy=%b done=%b completed=%0d",
                 N, cycles, code, c_busy, c_done, c_completed);
    endtask

    // opcode 1/2/4 分別為 START、SOFT_RESET、CLEAR_ERROR。
    // launch 和 clear_path 是預期出現的脈衝，gap 控制 AW/W 間距，hold_b 延遲回應握手。
    task automatic cmd(input int opcode, input bit launch, input bit clear_path,
                       input int gap, input int hold_b);
        int old_starts, old_resets;
        old_starts = starts;
        old_resets = soft_resets;
        expect_start = launch;
        expect_soft = clear_path;
        write_word(0, opcode, 1, gap, hold_b, 0);
        expect_start = 0;
        expect_soft = 0;
        if (starts != old_starts+launch || soft_resets != old_resets+clear_path)
            fail("command pulse total");
        if (opcode == 1 && !launch) rejected++;
    endtask

    task automatic cfg(input int a, input int value);
        write_word(a, value, 15, 0, 0, 0);
    endtask

    // 下列位址皆為十進位 Byte Offset。座標與步長使用 Q4.20 的整數編碼。
    task automatic setup_frame(input int w, h, m, x, y, dx, dy);
        cfg(16, w);
        cfg(20, h);
        cfg(40, m);
        cfg(24, x);
        cfg(28, y);
        cfg(32, dx);
        cfg(36, dy);
    endtask

    task automatic clear_error;
        cmd(4, 0, 0, 0, 0);
        check_error(0);
    endtask

    task automatic invalid_start(input int code);
        cmd(1, 0, 0, 0, 0);
        check_error(code);
        clear_error();
    endtask

    task automatic drain(input int count);
        while (!c_done) @(negedge clk);
        if (c_completed!==count || c_busy || !c_all || c_issued!==count) fail("drain");
        repeat (8) @(negedge clk);
        check_read(52, count);
        check_read(48, count);
        check_read(56, elapsed);
        check_read(60, 0);
        completed_checks++;
    endtask

    task automatic grid12;
        setup_frame(4, 3, 8, -2097152, -1048576, 1048576, 1048576);
        cmd(1, 1, 0, 0, 0);
        drain(12);
        check_read(4, 6);
    endtask

    task automatic test_limits;
        // 同時放入三種錯誤，依次修好尺寸、迭代上限及座標，確認回報順序。
        setup_frame(0, 1, 0, 3145729, 0, 0, 0);
        invalid_start(3);
        cfg(16, 1);
        invalid_start(4);
        cfg(40, 1);
        invalid_start(5);
        cfg(24, 0);
        cfg(20, 0);
        invalid_start(3);
        cfg(20, 4097);
        invalid_start(3);
        cfg(20, 1);
        cfg(16, 4097);
        invalid_start(3);
        cfg(16, 257);
        cfg(20, 256);
        invalid_start(3);

        // 單像素只取起點，步長即使取到 signed 極值也不會影響終點。
        setup_frame(1, 1, 1, -3145728, 3145728, -8388608, 8388607);
        cmd(1, 1, 0, 0, 0);
        drain(1);

        // 刻意放大跨度，確保終點不會因乘法溢位而落回合法範圍。
        setup_frame(4096, 1, 1, 0, 0, 4195328, 0);
        invalid_start(5);
        cfg(32, 0);
        cmd(1, 1, 0, 1, 0);
        drain(4096);
        setup_frame(1, 4096, 65535, 0, 0, 0, 0);
        cmd(1, 1, 0, -1, 0);
        drain(4096);
        setup_frame(2, 2, 8, 3145728, -3145728, -6291456, 6291456);
        cmd(1, 1, 0, 7, 32);
        drain(4);
        cfg(32, -6291457);
        invalid_start(5);
        cfg(32, -6291456);
        cfg(36, 6291457);
        invalid_start(5);
        cfg(36, 6291456);
        cfg(28, -3145729);
        invalid_start(5);

        // 非法命令留下首筆錯誤，後續 START 被拒絕，上一幀的 done 應保留。
        cmd(3, 0, 0, 0, 0);
        check_error(2);
        cmd(1, 0, 0, 0, 0);
        check_error(2);
        setup_frame(256, 256, 8, 0, 0, 0, 0);
        cmd(1, 0, 0, 0, 0);
        check_error(2);
        check_read(4, 14);
        check_read(52, 4);
        clear_error();
        check_read(4, 6);
        if (total_pixels!==65536) fail("P overflow");
        cmd(1, 1, 0, -7, 0);
        drain(65536);

        // CMD 寫入 0 或未選取最低 Byte 時，均不應觸發命令。
        write_word(0, 1, 14, 0, 0, 0);
        write_word(0, 0, 15, 0, 0, 0);
        check_error(0);
        cmd(8, 0, 0, 0, 0);
        check_error(2);
        cmd(2, 0, 1, 7, 32);
        check_error(0);
        check_read(4, 0);
        check_read(52, 0);
        check_read(56, 0);
        check_read(12, 32'h00801800+N);
        check_read(88, 32'h4d420100);
    endtask

    // 暫停 Sink 讓 busy 維持為 1。先測未選中有效 Byte，再測真正的設定寫入。
    task automatic test_busy;
        setup_frame(4, 3, 8, 0, 0, 0, 0);
        cfg(44, 1);
        stop_sink = 1;
        cmd(1, 1, 0, 0, 0);
        write_word(16, 0, 12, 0, 0, 0);
        write_word(24, 0, 8, 0, 0, 0);
        write_word(44, 0, 14, 0, 0, 0);
        write_word(0, 1, 14, 0, 0, 0);
        write_word(0, 0, 1, 0, 0, 0);
        write_word(5, 32'hff, 15, 0, 0, 0);
        check_error(0);
        cfg(16, 123);
        check_error(1);
        for (int a = 16; a <= 44; a += 4) begin
            cfg(a, ~expected[a]);
            read_word(a, 0);
        end
        cmd(2, 0, 0, 0, 0);
        cmd(4, 0, 0, 0, 0);
        cmd(1, 0, 0, 0, 0);
        check_error(1);
        stop_sink = 0;
        drain(12);
        check_read(4, 14);
        clear_error();
    endtask

    task automatic test_et;
        int prior;
        prior = collisions;
        setup_frame(3, 1, 8, 0, 0, 0, 0);
        stop_last = 1;
        cmd(1, 1, 0, 0, 0);
        while (!last_pending) @(negedge clk);
        repeat (5) begin
            if (!c_busy || c_done || !c_all || c_issued != 3 || c_completed != 2)
                fail("early completion during drain");
            @(negedge clk);
        end
        // 必須等到 write_commit 才釋放最後一筆。單獨收到 AW 或 W 時仍維持 Stall。
        release_at_commit = 1;
        cmd(1, 0, 0, -7, 32);
        stop_last = 0;
        release_at_commit = 0;
        if (collisions!=prior+1) fail("missing ET collision");
        check_error(1);
        check_read(4, 14);
        drain(3);
        cmd(1, 0, 0, 0, 0);
        check_error(1);
        clear_error();
        check_read(4, 6);
        cmd(1, 1, 0, 0, 0);
        drain(3);
        // 驗證兩幀之間不需插入 Reset 或 CLEAR_ERROR。
        cmd(1, 1, 0, 0, 0);
        drain(3);
    endtask

    task automatic test_reset(input int phase);
        // phase 0～4 分別在派工、計算、等待輸出、Queue 滿、最後一筆停頓時 Reset。
        // phase 5、6 只送 AW 或 W。每次 Reset 後都重跑 Grid12，檢查是否殘留舊交易。
        if (phase < 5) begin
            stop_sink = (phase == 2 || phase == 3);
            stop_last = (phase == 4);
            setup_frame(4, 3, 8, -2097152, -1048576, 1048576, 1048576);
            cmd(1, 1, 0, 0, 0);
        end
        case (phase)
            0: while (!(task_valid && c_issued != 0)) @(negedge clk);
            1: while (!(|core_computing) || c_issued < 2) @(negedge clk);
            2: while (!(|(core_result_valid & ~core_result_ready))) @(negedge clk);
            3: while (!fifo_full) @(negedge clk);
            4: while (!last_pending) @(negedge clk);
            5: begin
                s_axi_awaddr = 0;
                s_axi_awvalid = 1;
                @(negedge clk);
                s_axi_awvalid = 0;
                if (s_axi_awready || !s_axi_wready) fail("AW reset stimulus");
            end
            6: begin
                s_axi_wdata = 1;
                s_axi_wstrb = 1;
                s_axi_wvalid = 1;
                @(negedge clk);
                s_axi_wvalid = 0;
                if (s_axi_wready || !s_axi_awready) fail("W reset stimulus");
            end
        endcase
        $display("RESET phase=%0d issued=%0d completed=%0d q=%0d computing=%b waiting=%b",
                 phase, c_issued, c_completed, q, core_computing, core_result_valid & ~core_result_ready);
        reset_bus();
        stop_sink = 0;
        stop_last = 0;
        if (q != 0 || c_busy || c_done || c_all || c_cycles != 0 || task_valid || |core_result_valid)
            fail("stale state on reset");
        check_error(0);
        grid12();
    endtask

    task automatic test_m2;
        integrated = 1;
        reset_bus();
        test_limits();
        test_busy();
        test_et();
        for (int phase = 0; phase < 7; phase++) test_reset(phase);
        // 5 limits + 1 busy + 3 ET/restart + 7 grid12 recoveries.
        if (covered_errors !== 6'b111111 || collisions != 1 || soft_resets != 1 ||
            finished != 16 || finished != completed_checks || starts != finished+5)
            fail($sformatf("M2 expected 16 completed, 5 aborted, 1 collision; actual=%0d/%0d/%0d",
                           finished, starts-finished, collisions));
        $display("M2 N=%0d errors_covered=%b starts=%0d rejected_starts=%0d soft=%0d ET=%0d completed_frames=%0d aborted=5",
                 N, covered_errors, starts, rejected, soft_resets, collisions, finished);
        $display("PASS suite=a case=m2_N%0d seed=7 expected=16 observed=%0d errors=0",N,finished);
    endtask

    // 主測試流程
    initial begin
        reset_bus();
        init_table();

        // 測試全部 4096 個位址，包含非法及未對齊位址
        for (int a = 0; a < 4096; a++) begin
            read_word(a, 0);

            if (mapped[a]) begin
                words++;
                $display("MAP N=%0d offset=%03h mask=%08h read=%08h",N,a[11:0],writable[a],expected[a]);
            end

            write_word(a, a == 0 ? 0 : 32'hfedcbaff-a, 15, 0, 0, 0);
        end

        if (words!=WORDS) fail("mapped word count");

        // 測試所有 16 種 WSTRB 組合
        for (int a = 16; a <= 44; a += 4) begin
            for (int s = 0; s < 16; s++) begin
                write_word(a, ~expected[a], s, 0, 0, 0);
                read_word(a, 0);
            end
        end

        for (int s = 0; s < 16; s++)
            write_word(0, 32'hffffff04, s, 0, 0, 0);

        // 測試 AW/W 抵達順序、等待週期及讀寫衝突
        write_word(16, 32'h1234, 15, 1, 0, 0);
        write_word(16, 32'h5678, 15, -1, 0, 0);
        write_word(16, 32'h9abc, 15, 7, 32, 0);
        write_word(16, 32'hdef0, 15, -7, 0, 1);
        read_word(16, 0);

        // 測試讀取回應在 Backpressure 下是否保持原值
        read_word(48, 32);
        expected[48] = issued_pixels;
        read_word(48, 0);

        // 測試非法位址在 Backpressure 下的回應
        read_word(4095, 32);
        write_word(4095, 32'hdeadbeef, 15, 0, 32, 0);

        busy = 1;
        done = 0;
        all_issued = 0;
        expected[4] = 1;
        read_word(4, 0);

        busy = 0;
        expected[4] = 0;

        // 僅傳送 AW 後重置，確認未完成交易被清除
        s_axi_awaddr = 16;
        s_axi_awvalid = 1;

        @(negedge clk);
        s_axi_awvalid = 0;

        if (s_axi_awready !== 0 || s_axi_wready !== 1)
            fail("AW not captured");

        reset_bus();
        write_word(20, 32'hbeef, 15, -7, 0, 0);
        read_word(16, 0);
        read_word(20, 0);

        // 僅傳送 W 後重置，確認舊資料不會影響下一筆交易
        s_axi_wdata = 32'hbad0;
        s_axi_wstrb = 15;
        s_axi_wvalid = 1;

        @(negedge clk);
        s_axi_wvalid = 0;

        if (s_axi_wready !== 0 || s_axi_awready !== 1)
            fail("W not captured");

        reset_bus();
        write_word(24, 32'hf02468, 15, 7, 0, 0);
        read_word(20, 0);
        read_word(24, 0);

        // 確認測試結束後沒有多餘或延遲的回應
        repeat (8) begin
            @(negedge clk);

            if (s_axi_bvalid !== 0 || s_axi_rvalid !== 0 || dut.write_commit !== 0)
                fail("late response");
        end

        test_m2();
        // 檢查所有交易次數是否一致
        if (commits != writes || responses != writes || snapshots != reads)
            fail("totals");

        $display("coverage N=%0d INFO=%08h reads=%0d writes=%0d commits=%0d B=%0d R=%0d resets=%0d",
                  N, expected[12], reads, writes, commits, responses, snapshots, resets);

        $display("PASS suite=a case=axi%0d seed=N/A expected=%0d observed=%0d errors=0",N,WORDS,words);

        $finish;
    end
endmodule
