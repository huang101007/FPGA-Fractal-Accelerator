`timescale 1ns/1ps
// Observe the real system without driving its clock, reset or ready signals.
module collection_trace #(parameter integer N=1, D=64);
    tb_mb_system #(.N(N), .D(D)) system_tb();
    integer fd, frame = 0, cycle, sent;
    wire [N-1:0] valid = system_tb.dut.core_result_valid;
    wire [N-1:0] ready = system_tb.dut.core_result_ready;
    wire push = system_tb.dut.arb_valid && system_tb.dut.arb_ready;
    wire pop = system_tb.dut.head_valid && system_tb.dut.head_ready;
    wire issue = system_tb.dut.task_valid && system_tb.dut.task_ready;

    initial begin
        fd = $fopen("collection.csv","w");
        if (!fd) $fatal(1,"FAIL cannot open collection.csv");
        $fdisplay(fd,"frame,cycle,issue,task,valid,ready,data,ptr,locked,push,arb,pop,head,write,addr,value,q,done");
    end

    always @(posedge system_tb.clk) begin
        if (system_tb.dut.start) begin
            frame++;
            cycle = 0;
            sent = 0;
        end else if (system_tb.dut.busy) begin
            cycle++;
            if (issue) sent++;
            if (!system_tb.dut.head_ready || !system_tb.dut.arb_ready || system_tb.dut.fifo_full)
                $fatal(1,"FAIL unexpected stall frame=%0d cycle=%0d",frame,cycle);

            // Capture handshakes before the edge and count/done after register updates.
            if (issue || |valid || push || pop || system_tb.bram_en) begin
                $fwrite(fd,"%0d,%0d,%b,%h,%b,%b,%h,%0d,%b,%b,%h,%b,%h,%b,%h,%h,",
                        frame,cycle,issue,system_tb.dut.task_data,valid,ready,
                        system_tb.dut.core_result_data,system_tb.dut.arbiter.rr_ptr,
                        system_tb.dut.arbiter.locked,push,system_tb.dut.arb_data,
                        pop,system_tb.dut.head_data,system_tb.bram_en,
                        system_tb.bram_addr,system_tb.bram_wdata);
                #2;
                $fdisplay(fd,"%0d,%b",system_tb.dut.fifo.count,system_tb.dut.done);
                if (system_tb.dut.done) begin
                    $fflush(fd);
                    if (sent != system_tb.dut.completed_pixels)
                        $fatal(1,"FAIL incomplete frame %0d",frame);
                end
            end
        end
    end
endmodule
