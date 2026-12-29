`timescale 1ns/1ps
module tb_axi_lite_regs #(parameter integer N=4);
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

    axi_lite_regs #(.NUM_CORES(N)) dut (.*);
    always #5 clk = ~clk; // 100 MHz Clock

    // 參考模型：預期值、可寫入位元遮罩、合法位址
    bit [31:0] expected [0:4095], writable [0:4095];
    bit mapped [0:4095];

    // 測試過程中的交易統計
    int cycles, writes, commits, responses, reads, snapshots, words, resets;
    localparam integer WORDS = N==1 ? 28 : N==2 ? 33 : 43;

    // 回報錯誤並終止模擬
    task automatic fail(input string why);
        $display("FAIL suite=a spec=RC1-v3 case=axi%0d seed=N/A frame=N/A cycle=%0d ID=N/A lane=N/A fifo=N/A issued=N/A completed=N/A AW=%h W=%h strobe=%h AR=%h valid/ready AW=%b/%b W=%b/%b B=%b/%b R=%b/%b %s",
            N,cycles,s_axi_awaddr,s_axi_wdata,s_axi_wstrb,s_axi_araddr,
            s_axi_awvalid,s_axi_awready,s_axi_wvalid,s_axi_wready,s_axi_bvalid,s_axi_bready,
            s_axi_rvalid,s_axi_rready,why);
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
        if (cycles > 100000) fail("watchdog");
    end

    // 重置 DUT，確認暫存器與 AXI 介面回到初始狀態
    task automatic reset_bus;
        rst_n=0; resets++;
        repeat (2) @(negedge clk);
        if ({s_axi_awready,s_axi_wready,s_axi_arready,s_axi_bvalid,s_axi_rvalid,
             width,height,x_min,y_min,x_step,y_step,max_iter,dynamic_mode} !== '0)
            fail("reset state");

        for (int a=16; a<=44; a+=4) expected[a]=0;

        rst_n=1;
        @(negedge clk);
        if ({s_axi_awready,s_axi_wready,s_axi_arready} !== 3'b111)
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
        s_axi_rready=1;
        @(negedge clk);
        s_axi_rready=0;

        if (s_axi_rvalid !== 0 || snapshots != reads)
            fail("read response count");
    endtask

    // 發送讀取請求，並根據合法位址判斷預期回應
    task automatic read_word(input int a, input int hold_cycles);
        reads++;
        s_axi_araddr=a;
        s_axi_arvalid=1;

        if (s_axi_arready !== 1) fail("AR blocked");

        @(negedge clk);
        s_axi_arvalid=0;

        // OKAY = 0，SLVERR = 2
        take_read(expected[a], mapped[a] ? 0 : 2, hold_cycles);
    endtask

    // 分別傳送 AW 與 W，測試兩個 Channel 不同時抵達的情況
    // gap > 0：AW 先到；gap < 0：W 先到；gap = 0：同時抵達
    task automatic send_parts(input int a, input bit [31:0] value,
                              input bit [3:0] strobe, input int gap);
        s_axi_awaddr=a;
        s_axi_wdata=value;
        s_axi_wstrb=strobe;
        s_axi_awvalid=(gap>=0);
        s_axi_wvalid=(gap<=0);

        if ({s_axi_awready,s_axi_wready} !== 2'b11)
            fail("write channel blocked");

        repeat (gap<0 ? -gap : gap) begin
            @(negedge clk);
            s_axi_awvalid=0;
            s_axi_wvalid=0;

            // AW 與 W 尚未配對，不應執行寫入或產生回應
            if (s_axi_bvalid !== 0 || dut.write_commit !== 0 ||
                s_axi_awready !== (gap<0) || s_axi_wready !== (gap>0))
                fail("unpaired AW/W");

            // 修改已完成 Handshake 的訊號，確認 DUT 有正確保存資料
            if (gap>0) s_axi_awaddr=12'hfff;
            else begin
                s_axi_wdata=~value;
                s_axi_wstrb=0;
            end
        end

        s_axi_awvalid=(gap<=0);
        s_axi_wvalid=(gap>=0);

        @(negedge clk);
        s_axi_awvalid=0;
        s_axi_wvalid=0;
        writes++;

        // 確認 AW/W 配對成功，且 CMD 遵守 WSTRB
        if (dut.write_commit !== 1 || s_axi_bvalid !== 0 ||
            dut.command !== ((a==0 && strobe[0]) ? value[7:0] : 8'd0))
            fail("write pair or CMD mask");

        s_axi_awaddr=a;
        s_axi_wdata=value;
        s_axi_wstrb=strobe;
    endtask

    // 執行完整寫入交易，驗證寫入結果及 B Channel 回應
    task automatic write_word(input int a, input bit [31:0] value, input bit [3:0] strobe,
                              input int gap, input int hold_cycles, input bit collision);
        bit [1:0] resp;
        bit [31:0] old;

        old=expected[a];
        resp=(a==0 || writable[a]!=0) ? 0 : 2;
        send_parts(a,value,strobe,gap);

        // 測試同一週期讀寫相同位址
        if (collision) begin
            reads++;
            s_axi_araddr=a;
            s_axi_arvalid=1;

            if (!s_axi_arready) fail("AR blocked on write commit");
        end

        @(negedge clk);
        s_axi_arvalid=0;

        // 根據 WSTRB 更新參考模型中允許寫入的 Byte
        for (int j=0; j<4; j++)
            if (strobe[j] && writable[a]!=0)
                expected[a][8*j+:8]=value[8*j+:8];

        // 清除暫存器中不可寫入的位元
        if (writable[a]!=0) expected[a] &= writable[a];

        if (collision) take_read(old,0,0);

        // 模擬 B Channel Backpressure，確認回應穩定且不會重複寫入
        for (int k=0; k<=hold_cycles; k++) begin
            if (s_axi_bvalid !== 1 || s_axi_bresp !== resp || dut.write_commit !== 0 ||
                commits != writes || s_axi_awready !== 0 || s_axi_wready !== 0)
                fail($sformatf("expected B=%b actual=%b commits=%0d writes=%0d",resp,s_axi_bresp,commits,writes));

            if (k<hold_cycles) @(negedge clk);
        end

        // 完成 B Channel Handshake
        s_axi_bready=1;
        @(negedge clk);
        s_axi_bready=0;

        if (s_axi_bvalid !== 0 || responses!=writes)
            fail("write response count");

        // 確認 DUT 實際輸出與參考模型一致
        if ({width,height,x_min,y_min,x_step,y_step,max_iter,dynamic_mode} !==
            {expected[16][15:0],expected[20][15:0],expected[24][23:0],expected[28][23:0],
             expected[32][23:0],expected[36][23:0],expected[40][15:0],expected[44][0]} ||
             total_pixels !== expected[16]*expected[20])
            fail("configuration side effect");
    endtask

    // 初始化 Register Map 與參考模型
    task automatic init_table;
        int base;

        for (int a=0; a<=88; a+=4) mapped[a]=1;

        // 設定各暫存器允許寫入的位元
        writable[16]='hffff;
        writable[20]='hffff;

        for (int a=24; a<=36; a+=4)
            writable[a]='hffffff;

        writable[40]='hffff;
        writable[44]=1;

        expected[12]=32'h00801800+N;
        expected[88]=32'h4d420100;

        // 模擬系統狀態與已處理像素數量
        done=1;
        all_issued=1;
        expected[4]=6;

        issued_pixels=32'h12345678;
        completed_pixels=32'h12345677;
        expected[48]=issued_pixels;
        expected[52]=completed_pixels;

        // 初始化 64-bit 效能計數器的測試資料
        for (int a=56; a<88; a+=4)
            expected[a]=32'h8ace0000+a;

        cycle_count={expected[60],expected[56]};
        sched_stalls={expected[68],expected[64]};
        fifo_full_cycles={expected[76],expected[72]};
        out_stalls={expected[84],expected[80]};

        // 初始化每個 Core 專屬的效能統計暫存器
        for (int i=0; i<N; i++) begin
            base=256+32*i;

            for (int j=0; j<5; j++) begin
                mapped[base+4*j]=1;
                expected[base+4*j]=32'hba000000+base+j;
            end

            core_jobs[32*i+:32]=expected[base];
            core_work_cycles[64*i+:64]={expected[base+8],expected[base+4]};
            core_wait_cycles[64*i+:64]={expected[base+16],expected[base+12]};
        end
    endtask

    // 主測試流程
    initial begin
        reset_bus();
        init_table();

        // 測試全部 4096 個位址，包含非法及未對齊位址
        for (int a=0; a<4096; a++) begin
            read_word(a,0);

            if (mapped[a]) begin
                words++;
                $display("MAP N=%0d offset=%03h mask=%08h read=%08h",N,a[11:0],writable[a],expected[a]);
            end

            write_word(a, a==0 ? 0 : 32'hfedcbaff-a,15,0,0,0);
        end

        if (words!=WORDS) fail("mapped word count");

        // 測試所有 16 種 WSTRB 組合
        for (int a=16; a<=44; a+=4) begin
            for (int s=0; s<16; s++) begin
                write_word(a,~expected[a],s,0,0,0);
                read_word(a,0);
            end
        end

        for (int s=0; s<16; s++)
            write_word(0,32'hffffff04,s,0,0,0);

        // 測試 AW/W 抵達順序、等待週期及讀寫衝突
        write_word(16,32'h1234,15,1,0,0);
        write_word(16,32'h5678,15,-1,0,0);
        write_word(16,32'h9abc,15,7,32,0);
        write_word(16,32'hdef0,15,-7,0,1);
        read_word(16,0);

        // 測試讀取回應在 Backpressure 下是否保持原值
        read_word(48,32);
        expected[48]=issued_pixels;
        read_word(48,0);

        // 測試非法位址在 Backpressure 下的回應
        read_word(4095,32);
        write_word(4095,32'hdeadbeef,15,0,32,0);

        busy=1;
        done=0;
        all_issued=0;
        expected[4]=1;
        read_word(4,0);

        busy=0;
        expected[4]=0;

        // 僅傳送 AW 後重置，確認未完成交易被清除
        s_axi_awaddr=16;
        s_axi_awvalid=1;

        @(negedge clk);
        s_axi_awvalid=0;

        if (s_axi_awready !== 0 || s_axi_wready !== 1)
            fail("AW not captured");

        reset_bus();
        write_word(20,32'hbeef,15,-7,0,0);
        read_word(16,0);
        read_word(20,0);

        // 僅傳送 W 後重置，確認舊資料不會影響下一筆交易
        s_axi_wdata=32'hbad0;
        s_axi_wstrb=15;
        s_axi_wvalid=1;

        @(negedge clk);
        s_axi_wvalid=0;

        if (s_axi_wready !== 0 || s_axi_awready !== 1)
            fail("W not captured");

        reset_bus();
        write_word(24,32'hf02468,15,7,0,0);
        read_word(20,0);
        read_word(24,0);

        // 確認測試結束後沒有多餘或延遲的回應
        repeat (8) begin
            @(negedge clk);

            if (s_axi_bvalid !== 0 || s_axi_rvalid !== 0 || dut.write_commit !== 0)
                fail("late response");
        end

        // 檢查所有交易次數是否一致
        if (commits!=writes || responses!=writes || snapshots!=reads)
            fail("totals");

        $display("coverage N=%0d INFO=%08h reads=%0d writes=%0d commits=%0d B=%0d R=%0d resets=%0d",
                  N, expected[12],reads,writes,commits,responses,snapshots,resets);

        $display("PASS suite=a case=axi%0d seed=N/A expected=%0d observed=%0d errors=0",N,WORDS,words);

        $finish;
    end
endmodule