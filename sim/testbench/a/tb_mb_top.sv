`timescale 1ns / 1ps
`default_nettype none

// 只模擬外部 AXI Master 與 BRAM。從座標產生到寫回都使用正式 RTL。
module tb_mb_top;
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
        .NUM_CORES(1),
        .CORE_W(24),
        .FIFO_DEPTH(64),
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

    int frame, cycle, writes;
    bit issued, committed;
    logic signed [23:0] expected_x;
    logic [31:0] expected_word;
    logic [31:0] bram_word_0;

    task automatic fail(input string reason);
        $display("FAIL suite=a case=A08 spec=RC1-v3 seed=N/A frame=%0d cycle=%0d lane=0 ID=%h expected=%h actual=%h",
                 frame, cycle, dut.head_data[47:16], expected_word, bram_wdata);
        $display("head valid/ready=%b/%b fifo=%0d issued=%0d completed=%0d busy=%b done=%b",
                 dut.head_valid, dut.head_ready, dut.fifo.count, dut.issued_pixels,
                 dut.completed_pixels, dut.busy, dut.done);
        $fatal(1, "%s. Replay: xsim a08 -R", reason);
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

    // 1×1 只會寫 word 0。兩幀共用同一格記憶體，刻意不在 START 清空。
    // 先以拍前訊號判斷是否交接，再等暫存器更新，檢查拍後狀態。
    always @(posedge clk) begin
        if ({m_axis_tvalid, m_axis_tlast, m_axis_tkeep, m_axis_tdata} !== '0)
            fail("Stream active in BRAM mode");

        if (rst_n && dut.regs.command == 8'd2 && dut.path_rst_n !== 1'b0)
            fail("SOFT_RESET did not reset the data path");
        if (!dut.path_rst_n) begin
            if ({bram_en, bram_we} !== '0) fail("write during reset");
        end else begin
            if (dut.start) begin
                frame++;
                cycle = 0;
                issued = 0;
                committed = 0;
            end else if (frame != 0) begin
                cycle++;
            end

            // START 當拍載入座標，下一拍才把 ID 0 交給唯一的 Core。
            if ((dut.task_valid && dut.task_ready) !==
                (dut.core_task_valid[0] && dut.core_task_ready[0]))
                fail("source and lane 0 handshakes disagree");
            if (dut.task_valid && dut.task_ready) begin
                if (cycle != 1 || issued) fail("unexpected issue");
                if (dut.core_task_data !== {32'd0, expected_x, 24'd0})
                    fail($sformatf("wrong Task %h", dut.core_task_data));
                issued = 1;
                $display("ISSUE frame=%0d E%0d task=%h", frame, cycle, dut.core_task_data);
            end

            if (dut.head_ready !== 1'b1) fail("BRAM Sink not ready");
            if (dut.head_valid && dut.head_ready) begin
                // 必須先檢查完整 ID。否則 0x10000 被截成 16 bits 也會看似合法。
                if (!issued || committed || dut.head_data[47:16] !== 32'd0)
                    fail("missing issue, duplicate result or invalid ID");
                if (dut.busy !== 1'b1 || dut.done !== 1'b0 || dut.completed_pixels !== 0)
                    fail("completed before commit");
                if (bram_en !== 1'b1 || bram_we !== 4'hf || bram_addr !== 16'd0 ||
                    bram_wdata !== expected_word || dut.head_data[15:0] !== expected_word[15:0])
                    fail("BRAM write mismatch");

                bram_word_0 <= bram_wdata;
                writes++;
                committed = 1;
                $display("COMMIT frame=%0d E%0d ID=0 addr=%0d we=%h data=%0d",
                         frame, cycle, bram_addr, bram_we, bram_wdata);
            end else if ({bram_en, bram_we} !== '0) begin
                fail("BRAM write without commit");
            end

            #1;
            if (frame != 0) begin
                if (dut.issued_pixels !== {31'd0, issued} || dut.all_issued !== issued)
                    fail("issue counter or all_issued");
                if (dut.completed_pixels !== {31'd0, committed} ||
                    dut.done !== committed || dut.busy !== !committed)
                    fail("done must change on the commit edge");
            end
        end
    end

    task automatic run_point(input logic signed [23:0] x, input logic [31:0] iterations);
        expected_x = x;
        expected_word = iterations;
        write_reg(12'h018, {8'd0, x});
        write_reg(12'h000, 1);  // START
        wait (dut.done === 1'b1);

        // STATUS 的 done 和 all_issued 應為 1，busy 和 error 應為 0。
        @(negedge clk);
        s_axi_araddr = 12'h004;
        s_axi_arvalid = 1;
        do @(posedge clk); while (s_axi_arready !== 1'b1);
        @(negedge clk);
        s_axi_arvalid = 0;
        do @(posedge clk); while (s_axi_rvalid !== 1'b1);
        if (s_axi_rresp !== 2'b00 || s_axi_rdata !== 32'h6)
            fail($sformatf("STATUS expected=6 actual=%h", s_axi_rdata));

        repeat (8) @(negedge clk);
        if (writes != frame || bram_word_0 !== iterations)
            fail("unexpected write count or stored value");
    endtask

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1;
        s_axi_bready = 1;
        s_axi_rready = 1;

        // 軟重置時資料路徑必須清空，但 AXI 仍應回覆這次寫入。
        write_reg(12'h000, 2);

        // 兩幀共用 1×1、M=8。Y_MIN 和兩個步長沿用 Reset 的 0。
        write_reg(12'h010, 1);
        write_reg(12'h014, 1);
        write_reg(12'h028, 8);

        // Q4.20 的 1.0 是 2^20。第二幀僅改 X_MIN，不重置資料路徑。
        run_point(24'sh100000, 3);  // c = 1，z 依序為 1、2、5
        run_point(24'she00000, 8);  // c = -2，z 到達 2 後維持到上限
        if (frame != 2 || writes != 2) fail("expected two frames and two writes");
        $display("PASS suite=a case=A08 seed=N/A expected=2 observed=%0d errors=0", writes);
        $finish;
    end

    initial begin
        repeat (4096) @(posedge clk);
        fail("timeout");
    end
endmodule

`default_nettype wire
