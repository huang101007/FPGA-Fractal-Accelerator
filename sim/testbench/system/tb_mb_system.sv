`timescale 1ns/1ps
module tb_mb_system #(parameter integer N=1, D=64);
    bit clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic [11:0] awaddr, araddr;
    logic [31:0] wdata;
    bit awvalid, wvalid, arvalid;
    wire awready, wready, bvalid, arready, rvalid;
    wire [1:0] bresp, rresp;
    wire [31:0] rdata, bram_wdata;
    wire [15:0] bram_addr;
    wire [3:0] bram_we;
    wire bram_en, stream_valid;
    logic [31:0] memory [0:65535];
    logic [23:0] sample [0:2];
    integer seed, expected_total = 0;
    string injection;

    mb_top #(.NUM_CORES(N), .CORE_W(24), .FIFO_DEPTH(D), .USE_DMA(0)) dut (
        .clk(clk), .rst_n(rst_n),
        .s_axi_awaddr(awaddr), .s_axi_awprot(3'b0), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bvalid(bvalid), .s_axi_bready(1'b1), .s_axi_bresp(bresp),
        .s_axi_araddr(araddr), .s_axi_arprot(3'b0), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rvalid(rvalid), .s_axi_rready(1'b1), .s_axi_rresp(rresp), .s_axi_rdata(rdata),
        .bram_en(bram_en), .bram_we(bram_we), .bram_addr(bram_addr), .bram_wdata(bram_wdata),
        .m_axis_tvalid(stream_valid), .m_axis_tready(1'b0),
        .m_axis_tkeep(), .m_axis_tlast(), .m_axis_tdata()
    );

    scoreboard #(.N(N),.D(D)) monitor (
        .clk(clk), .rst_n(dut.path_rst_n), .start(dut.start), .busy(dut.busy),
        .done(dut.done), .all_issued(dut.all_issued),
        .dynamic_mode(dut.dynamic_mode), .task_valid(dut.task_valid), .task_ready(dut.task_ready), .task_data(dut.task_data),
        .lane_valid(dut.core_task_valid), .lane_ready(dut.core_task_ready),
        .lane_data(dut.core_task_data), .computing(dut.core_computing),
        .result_valid(dut.core_result_valid), .result_ready(dut.core_result_ready),
        .result_data(dut.core_result_data), .arb_valid(dut.arb_valid),
        .arb_ready(dut.arb_ready), .arb_data(dut.arb_data),
        .head_valid(dut.head_valid), .head_ready(dut.head_ready), .head_data(dut.head_data),
        .fifo_full(dut.fifo_full), .occupancy(dut.fifo.count),
        .bram_en(bram_en), .bram_we(bram_we), .bram_addr(bram_addr),
        .bram_wdata(bram_wdata), .stream_valid(stream_valid),
        .issued(dut.issued_pixels), .completed(dut.completed_pixels), .jobs(dut.core_jobs),
        .cycles(dut.cycle_count), .work(dut.core_work_cycles), .waiting(dut.core_wait_cycles),
        .stalls(dut.sched_stalls), .full_cycles(dut.fifo_full_cycles), .out_stalls(dut.out_stalls)
    );

    // 記憶體只接受實際寫入，不跟隨控制器重置。逐筆比對之外，還要驗證最終內容。
    always @(posedge clk)
        if (bram_en && bram_we == 4'hf) memory[bram_addr] <= bram_wdata;

    task automatic reset_bus;
        @(negedge clk);
        rst_n = 0;
        awvalid = 0;
        wvalid = 0;
        arvalid = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        @(negedge clk);
        if (bvalid || rvalid || !awready || !wready) monitor.fail("AXI_RESET",0,1);
    endtask

    // 下降緣送資料，正緣分別確認兩個通道。回應只在 valid 時取樣。
    task automatic wr(input logic [11:0] addr, input logic [31:0] data,
                      input logic [1:0] response = 0);
        @(negedge clk);
        awaddr = addr;
        wdata = data;
        awvalid = 1;
        wvalid = 1;
        while (awvalid || wvalid) begin
            @(posedge clk);
            if (awready) awvalid <= 0;
            if (wready) wvalid <= 0;
            @(negedge clk);
        end
        do @(posedge clk); while (!bvalid);
        if (bresp !== response) monitor.fail("BRESP",response,bresp);
    endtask

    task automatic rd(input logic [11:0] addr, input logic [31:0] expected,
                      input logic [1:0] response = 0);
        @(negedge clk);
        araddr = addr;
        arvalid = 1;
        do @(posedge clk); while (!arready);
        arvalid <= 0;
        do @(posedge clk); while (!rvalid);
        if (rresp !== response || rdata !== expected)
            monitor.fail("READ",{addr,response,expected},{addr,rresp,rdata});
    endtask

    task automatic configure(input string name, input integer w,h,x,y,dx,dy,m,mode);
        monitor.expected_mode = mode;
        monitor.load_frame(name,w*h,m);
        wr('h010,w);
        wr('h014,h);
        wr('h018,x);
        wr('h01c,y);
        wr('h020,dx);
        wr('h024,dy);
        wr('h028,m);
        wr('h02c,mode);
    endtask

    task automatic grid;
        configure("grid12",4,3,-2097152,-1048576,1048576,1048576,8,0);
    endtask

    task automatic readback;
        for (int i=0; i<monitor.pixels; i=i+1) begin
            if (memory[i] !== {16'b0,monitor.results[i][15:0]}) begin
                monitor.id = i;
                monitor.fail("READBACK",monitor.results[i][15:0],memory[i]);
            end
        end
        expected_total = expected_total + monitor.pixels;
    endtask

    task automatic finish_frame;
        wait (monitor.complete);
        @(negedge clk);
        readback();
        repeat (8) @(posedge clk);
        rd('h004,6);
        rd('h008,0);
        rd('h030,monitor.pixels);
        rd('h034,monitor.pixels);
        rd('h038,monitor.ticks);
        rd('h03c,monitor.ticks >> 32);
        rd('h040,monitor.stalled);
        rd('h044,monitor.stalled >> 32);
        rd('h048,0);
        rd('h04c,0);
        rd('h050,0);
        rd('h054,0);
        for (int i=0; i<N; i++) begin
            rd('h100+32*i,monitor.counts[i]);
            rd('h104+32*i,monitor.working[i]);
            rd('h108+32*i,monitor.working[i] >> 32);
            rd('h10c+32*i,monitor.blocked[i]);
            rd('h110+32*i,monitor.blocked[i] >> 32);
        end
    endtask

    task automatic run_frame;
        wr(0,1);
        finish_frame();
    endtask

    task automatic reject(input integer code);
        wr(0,1);
        rd(4,8);
        rd(8,code);
        rd('h030,0);
        rd('h034,0);
        wr(0,4);
        rd(8,0);
    endtask

    initial begin
        logic [63:0] schedule [0:99];
        string schedule_file;
        bit alternating;
        alternating = $value$plusargs("LONG_SEED=%d",seed);
        if (!alternating && !$value$plusargs("SEED=%d",seed)) $fatal(1,"FAIL missing SEED");
        if (!$value$plusargs("INJECT=%s",injection)) injection = "";
        monitor.seed = seed;
        monitor.injection = injection;
        reset_bus();
        rd('h058,32'h4d420100);
        rd('h00c,(D << 17) | 'h1800 | N);
        if (alternating) begin
            if (N != 4 || D != 2) monitor.fail("CONFIG",4,N);
            schedule_file = $sformatf("vectors/%0d.hex",seed);
            $readmemh(schedule_file,schedule);
            for (int i=0; i<100; i++) begin
                if ($isunknown(schedule[i])) monitor.fail("STIMULUS",i,0);
                configure($sformatf("s%0d_%0d",seed,i),17,13,
                          $signed(schedule[i][63:40]),$signed(schedule[i][39:16]),
                          65536,65536,schedule[i][15:0],i%2);
                run_frame();
            end
            if (monitor.finished != 100 || monitor.total != 22100 || expected_total != monitor.total)
                monitor.fail("TOTAL",22100,monitor.total);
            $display("PASS suite=system case=alternating seed=%0d expected=22100 observed=%0d errors=0 frames=100",seed,monitor.total);
            $finish;
        end
        if ($test$plusargs("MATRIX")) begin
            for (int mode=0; mode<2; mode++) begin
                configure("grid12",4,3,-2097152,-1048576,1048576,1048576,8,mode);
                run_frame();
                configure("17x13",17,13,2097152,-1572864,-262144,262144,16,mode);
                run_frame();
            end
            if (monitor.finished != 4 || monitor.total != 466 || expected_total != monitor.total)
                monitor.fail("TOTAL",466,monitor.total);
            $display("PASS suite=system case=matrix seed=N/A expected=466 observed=%0d errors=0 N=%0d D=%0d",monitor.total,N,D);
            $finish;
        end
        grid();
        run_frame();
        if (injection != "") $fatal(1,"FAIL injection not detected");

        // 每次拒絕後清錯。不合法參數必須留下對應錯碼，不能啟動工作。
        wr(0,2);
        rd(4,0);
        grid();
        wr('h010,0);    reject(3);
        wr('h010,4097); reject(3);
        wr('h010,4);
        wr('h014,0);    reject(3);
        wr('h014,4097); reject(3);
        wr('h010,257);
        wr('h014,256);  reject(3);
        grid();
        wr('h028,0);    reject(4);
        wr('h028,8);
        wr('h010,2);
        wr('h018,3145728);
        wr('h020,1);    reject(5);
        grid();
        wr('h014,2);
        wr('h01c,-3145728);
        wr('h024,-1);   reject(5);
        grid();
        wr(0,3);
        rd(8,2);
        wr(0,4);
        wr('h011,7,2);
        rd('h011,0,2);
        wr('h004,0,2);
        rd(8,0);
        wr(0,1);
        wr('h010,9);
        rd(8,1);
        rd('h010,4);
        wait (dut.done);
        wr(0,4);
        finish_frame();
        $display("REJECTIONS checked config=8 command=1 address=3 busy=1");

        // 單獨接收位址或資料後中斷，下一筆完整寫入不得與舊半筆拼在一起。
        @(negedge clk);
        awaddr = 'h010;
        awvalid = 1;
        @(posedge clk);
        if (!awready) monitor.fail("AW_ONLY",1,0);
        reset_bus();
        grid();
        run_frame();
        @(negedge clk);
        wdata = 99;
        wvalid = 1;
        @(posedge clk);
        if (!wready) monitor.fail("W_ONLY",1,0);
        reset_bus();
        grid();
        run_frame();

        // 派工停等、運算途中及結果抵達仲裁器時分別中斷，再跑完整小圖。
        wr(0,1);
        wait (dut.task_valid && !dut.task_ready && dut.issued_pixels >= 2);
        $display("ABORT dispatch issued=%0d",dut.issued_pixels);
        reset_bus();
        grid();
        run_frame();
        wr(0,1);
        wait (dut.core_computing && dut.completed_pixels >= 3);
        $display("ABORT computing completed=%0d",dut.completed_pixels);
        reset_bus();
        grid();
        run_frame();
        wr(0,1);
        wait (dut.core_result_valid);
        $display("ABORT result before arbitration");
        reset_bus();
        grid();
        run_frame();

        // 在末筆寫入當拍接收新命令，前幀完成到新幀啟動恰隔一拍。
        wr(0,1);
        wait (dut.head_valid && dut.head_data[47:16] == 11);
        fork
            wr(0,1);
            begin
                @(posedge clk);
                if (!bram_en || bram_addr !== 11) monitor.fail("LAST",11,bram_addr);
                @(negedge clk);
                readback();
                @(posedge clk);
                if (!dut.start || !dut.done) monitor.fail("RESTART",1,dut.start);
                $display("RESTART gap=1");
            end
        join
        finish_frame();

        configure("1x1",1,1,1048576,0,0,0,8,0);
        run_frame();
        configure("1x9",1,9,0,2097152,0,-524288,8,1);
        run_frame();
        configure("7x1",7,1,-3145728,0,1048576,0,8,0);
        run_frame();
        configure("17x13",17,13,2097152,-1572864,-262144,262144,16,1);
        run_frame();
        configure("256x256",256,256,2097152,2097152,0,0,8,0);
        run_frame();
        if ($test$plusargs("LONG")) begin
            $readmemh("vectors/sample.hex",sample);
            configure("sample",17,13,sample[0],sample[1],65536,65536,sample[2],1);
            run_frame();
        end
        grid();
        run_frame();
        if (monitor.finished != ($test$plusargs("LONG") ? 16 : 15))
            monitor.fail("FRAME_COUNT",$test$plusargs("LONG") ? 16 : 15,monitor.finished);
        if (expected_total !== monitor.total) monitor.fail("TOTAL",expected_total,monitor.total);
        $display("PASS suite=system case=single_core seed=%0d expected=%0d observed=%0d errors=0 frames=%0d",seed,expected_total,monitor.total,monitor.finished);
        $finish;
    end

    // AXI 回應或測試前置狀態若永遠沒出現，仍有全場上限。
    initial begin
        repeat ($test$plusargs("LONG_SEED") ? 12000000 : 3000000) @(posedge clk);
        monitor.fail("BUS_TIMEOUT",0,1);
    end
endmodule
