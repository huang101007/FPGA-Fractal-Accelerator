`timescale 1ns / 1ps
`default_nettype none

// 只模擬外部 AXI Master 與 BRAM。從座標產生到寫回都使用正式 RTL。
module tb_mb_top #(parameter integer N = 1, D = 64);
    bit clk, rst_n;
    always #5 clk = ~clk;

    bit [11:0] s_axi_awaddr, s_axi_araddr;
    bit [31:0] s_axi_wdata;
    bit s_axi_awvalid, s_axi_wvalid, s_axi_bready;
    bit s_axi_arvalid, s_axi_rready;
    wire s_axi_awready, s_axi_wready, s_axi_bvalid;
    wire s_axi_arready, s_axi_rvalid;
    wire [1:0] s_axi_bresp, s_axi_rresp;
    wire [31:0] s_axi_rdata;

    wire bram_en;
    wire [3:0] bram_we;
    wire [15:0] bram_addr;
    wire [31:0] bram_wdata;
    wire [63:0] m_axis_tdata;
    wire [7:0] m_axis_tkeep;
    wire m_axis_tlast, m_axis_tvalid;

    mb_top #(
        .NUM_CORES(N),
        .CORE_W(24),
        .FIFO_DEPTH(D),
        .USE_DMA(0)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awprot(3'b000),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(4'hf),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arprot(3'b000),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .bram_en(bram_en),
        .bram_we(bram_we),
        .bram_addr(bram_addr),
        .bram_wdata(bram_wdata),
        .m_axis_tdata(m_axis_tdata),
        .m_axis_tkeep(m_axis_tkeep),
        .m_axis_tlast(m_axis_tlast),
        .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(1'b0)
    );

    // 參考封包和實際寫入的記憶體分開保存。BRAM 跨幀保留，只有記帳表在 START 清空。
    logic [79:0] tasks [0:65535];
    logic [47:0] results [0:65535];
    logic [31:0] memory [0:65535];
    bit issued [0:65535];
    bit seen [0:65535];
    string vector_dir, image;
    int trace_file;
    int next_pixels, pixels, frame, finished, aborted, total_writes;
    int sent, returned, stored, queued;
    int cycles, work, stalls, waits, full_cycles, blocked;
    int first_write, last_issue;
    bit active, complete;
    longint unsigned deadline;

    int jobs [0:N-1], working [0:N-1], waiting [0:N-1], pending [0:N-1];
    int dispatch_ptr, seed, collisions, simultaneous;
    int arb_ptr, queued_id, hold_cycles;
    bit expected_mode;
    wire [N-1:0] accepts = dut.core_task_valid & dut.core_task_ready;
    wire [N-1:0] releases = dut.core_result_valid & dut.core_result_ready;
    wire issue = |accepts;
    wire result_fire = |releases;
    wire push = dut.arb_valid && dut.arb_ready;
    wire pop = dut.head_valid && dut.head_ready;

    task automatic fail(input string reason);
        $display("FAIL suite=a case=%s spec=RC1-v3 seed=%0d frame=%0d cycle=%0d N=%0d D=%0d mode=%b",
                 image, seed, frame, cycles, N, D, expected_mode);
        // 同一拍可能同時派工和寫回，需分別列出各段的 ID 和有效旗標。
        $display("ID task=%h core=%h arb=%h head=%h valid=%b%b%b%b",
                 dut.task_data[79:48], dut.core_result_data[47:16], dut.arb_data[47:16],
                 dut.head_data[47:16], dut.task_valid, dut.core_result_valid, dut.arb_valid, dut.head_valid);
        $display("task=%h core=%h arb=%h head=%h addr=%h data=%h",
                 dut.task_data, dut.core_result_data, dut.arb_data, dut.head_data, bram_addr, bram_wdata);
        $display("head valid/ready=%b/%b fifo=%0d expected issued/completed=%0d/%0d actual=%0d/%0d",
                 dut.head_valid, dut.head_ready, dut.fifo.count, sent, stored,
                 dut.issued_pixels, dut.completed_pixels);
        $display("accepts=%b releases=%b dispatch_ptr=%0d arb_ptr=%0d", accepts,releases,dispatch_ptr,arb_ptr);
        $fatal(1, "%s. Replay using the command at the start of the run log", reason);
    endtask

    // 下降沿驅動，下一個上升沿取樣。AW 和 W 同時提出，分別在握手後撤下。
    task automatic write_reg(input logic [11:0] address, input logic [31:0] value);
        bit got_address, got_data;
        @(negedge clk);
        s_axi_awaddr = address;
        s_axi_wdata = value;
        s_axi_awvalid = 1;
        s_axi_wvalid = 1;

        while (s_axi_awvalid || s_axi_wvalid) begin
            @(posedge clk);
            got_address = s_axi_awvalid && s_axi_awready;
            got_data = s_axi_wvalid && s_axi_wready;
            @(negedge clk);
            if (got_address) s_axi_awvalid = 0;
            if (got_data) s_axi_wvalid = 0;
        end

        // BREADY 一直為 1，看到 BVALID 的上升沿就是回應交接點。
        do @(posedge clk); while (s_axi_bvalid !== 1'b1);
        if (s_axi_bresp !== 2'b00)
            fail($sformatf("AXI write addr=%h BRESP=%b", address, s_axi_bresp));
    endtask

    // 每拍先讀取上升沿前的握手，獨立推算計數器，再等 DUT 的暫存器更新。
    always @(posedge clk) begin : monitor
        int id, target, winner, sum_jobs;
        logic [N-1:0] grant;
        bit last_write;
        last_write = 0;
        if ({m_axis_tvalid, m_axis_tlast, m_axis_tkeep, m_axis_tdata} !== '0)
            fail("Stream active in BRAM mode");
        if (rst_n && dut.regs.command == 8'd2 && dut.path_rst_n !== 1'b0)
            fail("SOFT_RESET did not reset the data path");
        if (rst_n && dut.regs.command == 8'd1 && dut.start !== 1'b1)
            fail("START rejected");

        if (!dut.path_rst_n) begin
            if ({bram_en, bram_we} !== '0) fail("write during reset");
            if (active) begin
                aborted++;
                $display("ABORT frame=%0d issued=%0d stored=%0d", frame, sent, stored);
            end
            active = 0;
            complete = 0;
            #1;
            if ({dut.busy, dut.done, dut.all_issued, dut.task_valid, dut.core_result_valid,
                 dut.core_computing, dut.fifo.count, dut.issued_pixels, dut.completed_pixels,
                 dut.cycle_count, dut.core_jobs, dut.core_work_cycles, dut.core_wait_cycles,
                 dut.sched_stalls, dut.fifo_full_cycles, dut.out_stalls} !== '0)
                fail("stale state after reset");
        end else begin
            if (dut.head_ready !== 1'b1) fail("BRAM Sink not ready");
            if ((dut.task_valid && dut.task_ready) !== issue || result_fire !== push)
                fail("handshake mismatch");
            if (bram_en !== pop || bram_we !== (pop ? 4'hf : 4'h0))
                fail("write enable mismatch");
            if ((!active || dut.start) && (issue || push || pop))
                fail("transfer outside active frame");

            if (dut.start) begin
                pixels = next_pixels;
                if (active || dut.total_pixels !== pixels) fail("unexpected START or size");
                if (dut.dynamic_mode !== expected_mode) fail("MODE");
                dispatch_ptr = 0;
                collisions = 0;
                simultaneous = 0;
                arb_ptr = 0;
                hold_cycles = 0;
                for (int i=0; i<N; i++) begin
                    jobs[i] = 0;
                    working[i] = 0;
                    waiting[i] = 0;
                    pending[i] = -1;
                end
                frame++;
                active = 1;
                complete = 0;
                sent = 0;
                returned = 0;
                stored = 0;
                queued = 0;
                cycles = 0;
                work = 0;
                waits = 0;
                stalls = 0;
                full_cycles = 0;
                blocked = 0;
                deadline = 1024 + 64'd1 * pixels * (32 * (dut.max_iter + 1) + 128);
                for (int i = 0; i < pixels; i++) begin
                    issued[i] = 0;
                    seen[i] = 0;
                end
                $display("START frame=%0d case=%s dynamic=%b pixels=%0d", frame, image, dut.dynamic_mode, pixels);
            end else if (active) begin
                cycles++;
                if (cycles > deadline) fail("frame timeout");
                // Each lane holds at most one task until the arbiter accepts its result.
                if ($countones(dut.core_result_valid) > 1) begin
                    collisions++;
                    $fdisplay(trace_file,"%0d,%0d,collision,-,%h,%b",frame,cycles,dut.core_result_data,dut.core_result_valid);
                end
                if (push && pop) simultaneous++;
                winner = -1;
                for (int i=0; i<N; i++) begin
                    if (dut.core_computing[i]) begin
                        working[i]++;
                        work++;
                    end
                    if (dut.core_result_valid[i]) begin
                        if (pending[i] < 0 || dut.core_result_data[48*i+:48] !== results[pending[i]])
                            fail($sformatf("lane %0d expected result ID=%0d",i,pending[i]));
                        if (!dut.core_result_ready[i]) begin
                            waiting[i]++;
                            waits++;
                        end
                    end
                    if (winner < 0 && dut.core_result_valid[(arb_ptr+i)%N])
                        winner = (arb_ptr+i)%N;
                end
                grant = 0;
                if (winner >= 0) grant[winner] = 1;
                if (dut.core_result_ready !== grant || dut.arb_valid !== (winner >= 0))
                    fail("arbiter priority");
                if (dut.task_valid && !dut.task_ready) stalls++;
                if (dut.fifo_full) full_cycles++;
                if (dut.head_valid && !dut.head_ready) blocked++;

                // 座標必須依序出現。Core 忙碌時，上游也必須保持同一筆封包。
                if (dut.task_valid !== (sent < pixels)) fail("source valid");
                if (dut.task_valid && dut.task_data !== tasks[sent])
                    fail($sformatf("Task expected=%h", tasks[sent]));
                if (cycles == 1 && !issue) fail("missing first issue");
                // Static holds its assigned lane. Dynamic skips busy lanes from the last grant.
                target = sent % N;
                if (expected_mode) begin
                    target = -1;
                    for (int i=0; i<N; i++)
                        if (target < 0 && dut.core_task_ready[(dispatch_ptr+i)%N])
                            target = (dispatch_ptr+i)%N;
                end
                grant = 0;
                if (dut.task_valid && target >= 0) grant[target] = 1;
                if (dut.core_task_valid !== grant || accepts !== (grant & dut.core_task_ready))
                    fail("scheduler lane");
                if (image == "hold" && sent == N && !issue && !dut.core_task_ready[0] &&
                    $countones(dut.core_task_ready) == N-1)
                    hold_cycles++;
                if (issue) begin
                    if (dut.core_task_data[80*target+:80] !== tasks[sent] ||
                        tasks[sent][79:48] !== sent || pending[target] != -1)
                        fail($sformatf("lane %0d Task expected=%h",target,tasks[sent]));
                    $fdisplay(trace_file, "%0d,%0d,issue,%0d,%h,%0d", frame, cycles, sent, dut.task_data,target);
                    if (expected_mode) dispatch_ptr = (target+1)%N;
                    pending[target] = sent;
                    jobs[target]++;
                    issued[sent] = 1;
                    sent++;
                    last_issue = cycles;
                end

                if (result_fire) begin
                    id = pending[winner];
                    if (dut.arb_data !== results[id]) fail("arbiter payload");
                    $fdisplay(trace_file, "%0d,%0d,core,%0d,%h,%0d",frame,cycles,id,dut.arb_data,winner);
                    $fdisplay(trace_file, "%0d,%0d,push,%0d,%h,%0d",frame,cycles,id,dut.arb_data,winner);
                    pending[winner] = -1;
                    arb_ptr = (winner+1)%N;
                    returned++;
                end

                // 先檢查完整 ID，再看低 16 位地址，避免截位掩蓋越界。
                if (pop) begin
                    id = dut.head_data[47:16];
                    if (queued != 1 || id !== queued_id || id >= pixels || !issued[id] || seen[id])
                        fail("unexpected FIFO head or duplicate ID");
                    if (dut.head_data !== results[id] || bram_addr !== id[15:0] ||
                        bram_wdata !== {16'd0, results[id][15:0]})
                        fail($sformatf("BRAM expected ID=%0d Result=%h", id, results[id]));
                    $fdisplay(trace_file, "%0d,%0d,pop,%0d,%h,-", frame, cycles, id, dut.head_data);
                    $fdisplay(trace_file, "%0d,%0d,write,%0d,%h,-", frame, cycles, bram_addr, bram_wdata);
                    memory[bram_addr] = bram_wdata;
                    seen[id] = 1;
                    stored++;
                    if (stored == 1) first_write = cycles;
                end
                if (push) queued_id = dut.arb_data[47:16];
                queued = queued + push - pop;
                if (stored == pixels) begin
                    last_write = 1;
                    active = 0;
                    complete = 1;
                end
            end

            // 同一拍可同時派工和寫回。未交付的像素只可能留在 Core 或 FIFO。
            #1;
            // AW 和 W 收齊後，軟重置可能已拉低 Ready，下一個上升沿才會清除狀態。
            sum_jobs = 0;
            for (int i=0; i<N; i++) begin
                if (dut.path_rst_n &&
                    $onehot({dut.core_task_ready[i],dut.core_computing[i],dut.core_result_valid[i]}) !== 1'b1)
                    fail("Core state");
                sum_jobs += jobs[i];
                if ((active || complete) && (dut.core_jobs[32*i+:32] !== jobs[i] ||
                    dut.core_work_cycles[64*i+:64] !== working[i] ||
                    dut.core_wait_cycles[64*i+:64] !== waiting[i]))
                    fail($sformatf("lane %0d counters",i));
                if (last_write) begin
                    if (pending[i] != -1 || working[i]+waiting[i]+jobs[i] > cycles)
                        fail("lane not drained");
                    if (image == "grid12" && !expected_mode && jobs[i] != 12/N)
                        fail("grid distribution");
                    $display("LANE frame=%0d lane=%0d jobs=%0d work=%0d wait=%0d",frame,i,jobs[i],working[i],waiting[i]);
                end
            end
            if (dut.busy !== active || dut.done !== complete)
                fail("busy/done must change on the last write");
            if (active || complete) begin
                if (dut.issued_pixels !== sent || sum_jobs != sent ||
                    dut.completed_pixels !== stored || dut.all_issued !== (sent == pixels))
                    fail("pixel counters or all_issued");
                if (dut.cycle_count !== cycles || dut.sched_stalls !== stalls ||
                    dut.fifo_full_cycles !== full_cycles || dut.out_stalls !== blocked)
                    fail("cycle counters");
                if (dut.fifo.count !== queued || queued > 1 || blocked != 0 || full_cycles != 0)
                    fail("BRAM path occupancy or stall");
                if (stored > sent || sent > pixels ||
                    sent - stored !== queued + $countones(dut.core_computing) + $countones(dut.core_result_valid))
                    fail("pixel conservation");
            end

            // 每幀只掃描有效範圍。即使舊值恰好相同，缺少寫入仍會被 seen 抓到。
            if (last_write) begin
                if (returned != pixels || queued != 0)
                    fail("incomplete drain or negative idle");
                for (int i = 0; i < pixels; i++) begin
                    if (!seen[i] || memory[i] !== {16'd0, results[i][15:0]})
                        fail($sformatf("missing or incorrect word %0d", i));
                end
                $display("FLOW frame=%0d collision=%0d simultaneous=%0d",frame,collisions,simultaneous);
                finished++;
                total_writes += stored;
                $display("DONE frame=%0d writes=%0d last=%0d cycles=%0d work=%0d wait=%0d stalls=%0d full=%0d out=%0d first_latency=%0d drain=%0d",
                         frame, stored, stored-1, cycles, work, waits, stalls, full_cycles,
                         blocked, first_write-1, cycles-last_issue);
            end
        end
    end

    // 同步重置跨過三個上升沿。半筆寫入的 Valid 也必須撤下，不能帶到下一幀。
    task automatic reset_bus;
        rst_n = 0;
        s_axi_awvalid = 0;
        s_axi_wvalid = 0;
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1;
        s_axi_bready = 1;
        s_axi_rready = 1;
    endtask

    task automatic check_completion;
        wait (dut.done === 1'b1);
        repeat (8) @(negedge clk);

        // STATUS 的 done 和 all_issued 應為 1，busy 和 error 應為 0。
        s_axi_araddr = 12'h004;
        s_axi_arvalid = 1;
        do @(posedge clk); while (s_axi_arready !== 1'b1);
        @(negedge clk);
        s_axi_arvalid = 0;
        do @(posedge clk); while (s_axi_rvalid !== 1'b1);
        if (s_axi_rresp !== 2'b00 || s_axi_rdata !== 32'h6)
            fail($sformatf("STATUS expected=6 actual=%h", s_axi_rdata));
    endtask

    // 保留兩筆手算單點，沒有外部向量時仍可單獨驗證寫入與覆寫。
    task automatic run_point(input logic signed [23:0] x, input logic [15:0] iterations);
        next_pixels = 1;
        tasks[0] = {32'd0, x, 24'd0};
        results[0] = {32'd0, iterations};
        write_reg(12'h018, {8'd0, x});
        write_reg(12'h000, 1);
        check_completion();
    endtask

    // AXI 設定和預期封包來自同一組固定測資。座標與步長以 signed Q4.20 編碼。
    task automatic configure(
        input string name,
        input int width, height,
        input int x_min, y_min, x_step, y_step,
        input int max_iter,
        input bit dynamic_mode
    );
        string directory;
        image = name;
        expected_mode = dynamic_mode;
        next_pixels = width * height;
        directory = {vector_dir, "/t2/", name};
        for (int i = 0; i < next_pixels; i++) begin
            tasks[i] = 'x;
            results[i] = 'x;
        end
        $readmemh({directory, "/task.hex"}, tasks, 0, next_pixels - 1);
        $readmemh({directory, "/result.hex"}, results, 0, next_pixels - 1);

        write_reg(12'h010, width);
        write_reg(12'h014, height);
        write_reg(12'h018, x_min);
        write_reg(12'h01c, y_min);
        write_reg(12'h020, x_step);
        write_reg(12'h024, y_step);
        write_reg(12'h028, max_iter);
        write_reg(12'h02c, dynamic_mode);
    endtask

    task automatic start_and_check;
        write_reg(12'h000, 1);
        check_completion();
    endtask

    task automatic configure_grid(input bit dynamic_mode);
        configure("grid12", 4, 3, -2097152, -1048576, 1048576, 1048576, 8, dynamic_mode);
    endtask

    initial begin
        logic [31:0] old_tail;
        time last_edge;
        logic [63:0] schedule [0:99];
        string schedule_file;
        bit full_run;
        full_run = $value$plusargs("VECTORS=%s", vector_dir);
        image = "reset";
        trace_file = $fopen("events.csv", "w");
        if (!trace_file) fail("cannot open events.csv");
        $fdisplay(trace_file, "frame,cycle,event,id,payload,lane");
        for (int i = 0; i < 65536; i++)
            memory[i] = 32'ha5000000 + i;

        reset_bus();
        write_reg(12'h000, 2);
        write_reg(12'h010, 1);
        write_reg(12'h014, 1);
        write_reg(12'h028, 8);
        image = "plus1";
        run_point(24'sh100000, 3);
        image = "equal";
        run_point(24'she00000, 8);
        if (finished != 2 || total_writes != 2) fail("point count");

        // 未指定向量目錄時只執行單點測試，不能將它視為完整回歸。
        if (!full_run) begin
            $fclose(trace_file);
            $display("PASS suite=a case=A08 seed=N/A expected=2 observed=%0d errors=0", total_writes);
            $finish;
        end

        if ($test$plusargs("STATIC")) begin
            configure_grid(0);
            start_and_check();
            configure("hold",5,1,0,0,786432,0,64,0);
            start_and_check();
            if (N > 1 && hold_cycles < 32) fail("insufficient head-of-line blocking");
            $display("HOLD n=%0d cycles=%0d",N,hold_cycles);
            $fclose(trace_file);
            if (finished != 4 || total_writes != 19) fail("static totals");
            $display("PASS suite=a case=static seed=N/A expected=19 observed=%0d errors=0",total_writes);
            $finish;
        end

        if ($value$plusargs("LONG_SEED=%d",seed)) begin
            if (N != 4 || D != 2) fail("long configuration");
            schedule_file = $sformatf("%s/%0d.hex",vector_dir,seed);
            $readmemh(schedule_file,schedule);
            for (int i=0; i<100; i++) begin
                if ($isunknown(schedule[i])) fail("missing stimulus");
                configure($sformatf("s%0d_%0d",seed,i),17,13,
                          $signed(schedule[i][63:40]),$signed(schedule[i][39:16]),
                          65536,65536,schedule[i][15:0],i%2);
                start_and_check();
            end
            $fclose(trace_file);
            if (finished != 102 || total_writes != 22102) fail("long totals");
            $display("PASS suite=a case=alternating seed=%0d expected=22100 observed=%0d errors=0",seed,total_writes-2);
            $finish;
        end

        for (int mode = 0; mode <= 1; mode++) begin
            // 依序傳入寬、高、起點、步長、迭代上限與排程模式。
            configure_grid(mode);
            start_and_check();
            configure("1x9", 1, 9, 0, 2097152, 0, -524288, 8, mode);
            start_and_check();
            configure("7x1", 7, 1, -3145728, 0, 1048576, 0, 8, mode);
            start_and_check();
            configure("17x13", 17, 13, 2097152, -1572864, -262144, 262144, 16, mode);
            start_and_check();

            // 大圖最後一筆寫入 word 65535，小圖只允許覆寫 word 0。
            configure("256x256", 256, 256, 2097152, 2097152, 0, 0, 8, mode);
            start_and_check();
            old_tail = memory[65535];
            configure("1x1", 1, 1, 1048576, 0, 0, 0, 8, mode);
            start_and_check();
            if (memory[65535] !== old_tail) fail("small frame changed old tail");
        end

        if ($test$plusargs("MATRIX")) begin
            // Reverse the order with identical input on the same elaborated DUT.
            configure_grid(1);
            start_and_check();
            configure_grid(0);
            start_and_check();
            $fclose(trace_file);
            if (finished != 16 || total_writes != 131598) fail("matrix totals");
            $display("PASS suite=a case=matrix seed=N/A expected=131598 observed=%0d errors=0",total_writes);
            $finish;
        end

        // 最後一筆進入 FIFO 後，讓 AW/W 在寫回當拍被接收。
        // 下一拍才提交 START，此時前幀 busy 剛解除，設定和向量都不必改。
        configure_grid(0);
        write_reg(12'h000, 1);
        wait (dut.head_valid && dut.head_data[47:16] == 11);
        fork
            write_reg(12'h000, 1);
            begin
                @(posedge clk);
                if (!pop || dut.completed_pixels !== 11) fail("expected last write");
                last_edge = $time;
                @(posedge clk);
                if (!dut.start || !dut.done || dut.busy) fail("missed earliest restart");
                $display("RESTART last_write=%0d start=%0d", last_edge, $time);
            end
        join
        check_completion();

        // 分別在派工、計算和末筆即將寫回時中止，再測只有 AW 或 W 的半筆交易。
        // 每次都用完整的小圖重跑，不依賴 Reset 擦除 BRAM 內容。
        for (int phase = 0; phase < 5; phase++) begin
            if (phase < 3) write_reg(12'h000, 1);
            case (phase)
                0: do @(negedge clk); while (!(issue && sent == 1));
                1: do @(negedge clk); while (!(dut.core_computing[0] && stored >= 2));
                2: do @(negedge clk); while (!(pop && stored == 11));
                3: begin
                    @(negedge clk);
                    s_axi_awaddr = 0;
                    s_axi_awvalid = 1;
                    @(negedge clk);
                    if (s_axi_awready || !s_axi_wready) fail("expected buffered AW");
                end
                4: begin
                    @(negedge clk);
                    s_axi_wdata = 1;
                    s_axi_wvalid = 1;
                    @(negedge clk);
                    if (s_axi_wready || !s_axi_awready) fail("expected buffered W");
                end
            endcase
            $display("RESET phase=%0d frame=%0d sent=%0d stored=%0d", phase, frame, sent, stored);
            reset_bus();
            configure_grid(0);
            start_and_check();
        end

        $fclose(trace_file);
        // 兩個單點、兩輪各六種尺寸、連續兩幀，以及五次復原。中止幀不計入總筆數。
        if (finished != 21 || aborted != 3 || total_writes != 131658)
            fail($sformatf("finished=%0d aborted=%0d writes=%0d", finished, aborted, total_writes));
        $display("PASS suite=a case=A09 seed=N/A expected=131658 observed=%0d errors=0", total_writes);
        $finish;
    end

    // 額外限制整場模擬時間，涵蓋 AXI 未回應或 START 未生效的情況。
    initial begin
        repeat ($test$plusargs("LONG_SEED") ? 12000000 : 2000000) @(posedge clk);
        fail("timeout");
    end
endmodule

`default_nettype wire
