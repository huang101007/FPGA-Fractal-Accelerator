`timescale 1ns/1ps
// Drive only the FIFO receiver. The BRAM sink in mb_top remains always ready.
module tb_final_stall;
    bit clk, rst_n, arb_valid, head_ready;
    logic [47:0] arb_data;
    wire arb_ready, head_valid, fifo_full;
    wire [47:0] head_data;
    always #5 clk = ~clk;
    result_fifo #(.FIFO_DEPTH(2)) dut (.*);

    initial begin
        repeat (2) @(negedge clk);
        rst_n = 1;
        arb_valid = 1;
        arb_data = 48'h000000000007;
        @(posedge clk);
        if (arb_ready !== 1) $fatal(1,"FAIL first push");
        @(negedge clk);
        arb_data = 48'h000000010009;
        @(posedge clk);
        if (arb_ready !== 1) $fatal(1,"FAIL final push");
        @(negedge clk);
        arb_valid = 0;
        head_ready = 1;
        @(posedge clk);
        if ({fifo_full,arb_ready,head_valid,head_data} !== {3'b101,48'h000000000007})
            $fatal(1,"FAIL full FIFO");
        @(negedge clk);
        head_ready = 0;
        repeat (32) begin
            @(posedge clk);
            if ({fifo_full,arb_ready,head_valid,head_data} !== {3'b011,48'h000000010009})
                $fatal(1,"FAIL unstable final word");
        end
        @(negedge clk);
        head_ready = 1;
        @(posedge clk);
        if ({head_valid,head_data} !== {1'b1,48'h000000010009}) $fatal(1,"FAIL final pop");
        repeat (8) begin
            @(posedge clk);
            if (head_valid !== 0 || dut.count !== 0) $fatal(1,"FAIL extra result");
        end
        $display("PASS suite=a case=final_stall seed=N/A expected=2 observed=2 errors=0 held=32");
        $finish;
    end
endmodule
