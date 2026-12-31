`timescale 1ns / 1ps
// C-01 regression + C-02 directed C-T1 draft. Vivado execution pending.
module tb_coord_gen;
    reg clk = 0;
    reg rst_n = 0;
    reg start = 0;
    reg [15:0] width = 0, height = 0;
    reg signed [23:0] x_min = 0, y_min = 0, x_step = 0, y_step = 0;
    reg task_ready = 0;
    wire task_valid;
    wire [79:0] task_data;
    integer cycle = 0;
    integer observed = 0;

    coord_gen dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .width(width), .height(height), .x_min(x_min), .y_min(y_min),
        .x_step(x_step), .y_step(y_step), .task_valid(task_valid),
        .task_ready(task_ready), .task_data(task_data)
    );
    always #5 clk = ~clk;
    always @(posedge clk) cycle <= cycle + 1;

    // Independent quotient/remainder model, not the DUT's accumulator.
    function automatic [79:0] expected_task(input integer id);
        reg signed [23:0] ex, ey;
        begin
            ex = -2097152 + (id % 3) * 1048576;
            ey = -1048576 + (id / 3) * 1048576;
            expected_task = {id[31:0], ex, ey};
        end
    endfunction

    task automatic check_idle(input integer frame, input integer count);
        integer k;
        begin
            for (k = 0; k < count; k = k+1) begin
                @(negedge clk);
                task_ready = 1;
                @(posedge clk);
                if (task_valid !== 1'b0)
                    $fatal(1,"FAIL C01 frame=%0d cycle=%0d unexpected valid data=%h ready=%b",frame,cycle,task_data,task_ready);
            end
        end
    endtask

    task automatic run_frame(input integer frame, input integer stalls);
        integer id, stalled;
        reg [79:0] exp_data;
        begin
            @(negedge clk);
            width = 3; height = 2;
            x_min = -24'sd2097152; y_min = -24'sd1048576;
            x_step = 24'sd1048576; y_step = 24'sd1048576;
            task_ready = 1;
            start = 1;
            @(posedge clk); // E0: load configuration, no task fire.
            if (task_valid !== 1'b0)
                $fatal(1,"FAIL C01 frame=%0d cycle=%0d task_valid before start=%b",frame,cycle,task_valid);
            id = 0; stalled = 0;
            while (id < 6) begin
                @(negedge clk);
                start = 0;
                task_ready = !(id == 2 && stalled < stalls);
                @(posedge clk); // E1 onward: sample before NBA updates.
                exp_data = expected_task(id);
                if (task_valid !== 1'b1 || task_data !== exp_data)
                    $fatal(1,"FAIL C01 frame=%0d cycle=%0d id=%0d expected=%h actual=%h valid=%b ready=%b",frame,cycle,id,exp_data,task_data,task_valid,task_ready);
                if (task_ready) begin
                    $display("FIRE frame=%0d cycle=%0d id=%0d cx_raw=%0d cy_raw=%0d",frame,cycle,id,$signed(task_data[47:24]),$signed(task_data[23:0]));
                    id = id + 1;
                    observed = observed + 1;
                end else begin
                    stalled = stalled + 1;
                    $display("STALL frame=%0d cycle=%0d id=%0d data=%h",frame,cycle,id,task_data);
                end
            end
            if (stalled != stalls)
                $fatal(1,"FAIL C01 frame=%0d expected stalls=%0d observed=%0d",frame,stalls,stalled);
            check_idle(frame,8);
        end
    endtask

    // C02 independent reference: integer quotient/remainder, not RTL accumulation.
    integer c02_observed = 0;
    function automatic [79:0] shape_task(input integer id, w, x0, y0, dx, dy);
        reg signed [23:0] ex, ey;
        begin
            ex = x0 + (id % w) * dx;
            ey = y0 + (id / w) * dy;
            shape_task = {id[31:0], ex, ey};
        end
    endfunction

    task automatic start_shape(input integer w, h, x0, y0, dx, dy);
        begin
            @(negedge clk);
            width = w; height = h;
            x_min = x0; y_min = y0; x_step = dx; y_step = dy;
            task_ready = 0; start = 1;
            @(posedge clk);
            if (task_valid !== 0) $fatal(1,"FAIL C02 E0 unexpected valid cycle=%0d",cycle);
        end
    endtask

    task automatic run_shape(input integer frame, w, h, x0, y0, dx, dy);
        integer id, hold_count, k, p;
        reg [79:0] exp_data;
        begin
            p = w*h;
            start_shape(w,h,x0,y0,dx,dy);
            for (id=0; id<p; id=id+1) begin
                exp_data=shape_task(id,w,x0,y0,dx,dy);
                // When targets coincide (e.g. 1x1), exercise each 32-cycle hold.
                hold_count=(id==0 ? 32 : 0)+(id==w-1 ? 32 : 0)+(id==p-1 ? 32 : 0);
                for (k=0; k<=hold_count; k=k+1) begin
                    @(negedge clk); start=0; task_ready=(k==hold_count);
                    @(posedge clk);
                    if (task_valid !== 1'b1 || task_data !== exp_data)
                        $fatal(1,"FAIL C02 frame=%0d cycle=%0d id=%0d expected=%h actual=%h valid=%b ready=%b",frame,cycle,id,exp_data,task_data,task_valid,task_ready);
                end
                c02_observed=c02_observed+1;
            end
            check_idle(frame,8);
            $display("CASE C02 frame=%0d shape=%0dx%0d observed=%0d last_id=%0d",frame,w,h,p,p-1);
        end
    endtask

    task automatic abort_stalled;
        reg [79:0] exp_data;
        integer id;
        begin
            start_shape(4,3,-2097152,-1048576,1048576,1048576);
            // Send first two points, then reset with a valid, unaccepted third point.
            for (id=0; id<2; id=id+1) begin
                @(negedge clk); start=0; task_ready=1;
                @(posedge clk);
                exp_data=shape_task(id,4,-2097152,-1048576,1048576,1048576);
                if (task_valid !== 1'b1 || task_data !== exp_data)
                    $fatal(1,"FAIL C02 reset prelude id=%0d expected=%h actual=%h",id,exp_data,task_data);
            end
            @(negedge clk); task_ready=0;
            @(posedge clk);
            exp_data=shape_task(2,4,-2097152,-1048576,1048576,1048576);
            if (task_valid !== 1'b1 || task_data !== exp_data)
                $fatal(1,"FAIL C02 reset stalled id=2 expected=%h actual=%h",exp_data,task_data);
            @(negedge clk); rst_n=0;
            repeat (2) @(posedge clk);
            @(negedge clk);
            if (task_valid !== 1'b0) $fatal(1,"FAIL C02 reset did not clear valid");
            rst_n=1;
            check_idle(8,8);
        end
    endtask

    initial begin
        repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1;
        run_frame(0,0);
        run_frame(1,3);
        if (observed != 12) $fatal(1,"FAIL C01 expected=12 observed=%0d",observed);
        $display("PASS suite=c case=C01 seed=N/A expected=12 observed=%0d errors=0",observed);
        if (!$test$plusargs("C01_ONLY")) begin
            run_shape(2,1,1,-3145728,3145728,0,0);
            run_shape(3,1,9,0,-2097152,0,524288);
            run_shape(4,7,1,3145728,-3145728,-1048576,0);
            run_shape(5,4,3,-2097152,-1048576,1048576,1048576);
            run_shape(6,17,13,1048576,-1048576,-65536,131072);
            run_shape(7,256,256,-3145728,3145728,16384,-16384);
            abort_stalled();
            // Different settings after reset, then recover with grid12 as I8 T4.
            run_shape(9,3,2,1048576,0,-524288,0);
            run_shape(10,4,3,-2097152,-1048576,1048576,1048576);
            if (c02_observed != 65804) $fatal(1,"FAIL C02 expected=65804 observed=%0d",c02_observed);
            $display("PASS suite=c case=C02 seed=N/A expected=65804 observed=%0d errors=0",c02_observed);
        end
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1,"FAIL timeout cycle=%0d C01_observed=%0d C02_observed=%0d",cycle,observed,c02_observed);
    end
endmodule
