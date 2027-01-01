`timescale 1ns/1ps
// 只觀察資料路徑，所有刺激由頂層的 AXI master 提供。
module scoreboard #(parameter integer N=1, D=64) (
    input wire clk, rst_n, start, busy, done, all_issued,
    input wire task_valid, task_ready, dynamic_mode,
    input wire [N-1:0] lane_valid, lane_ready, computing,
    input wire [N-1:0] result_valid, result_ready,
    input wire arb_valid, arb_ready,
    input wire head_valid, head_ready, fifo_full,
    input wire [$clog2(D):0] occupancy,
    input wire [79:0] task_data,
    input wire [80*N-1:0] lane_data,
    input wire [48*N-1:0] result_data,
    input wire [47:0] arb_data, head_data,
    input wire bram_en, stream_valid,
    input wire [3:0] bram_we,
    input wire [15:0] bram_addr,
    input wire [31:0] bram_wdata, issued, completed,
    input wire [32*N-1:0] jobs,
    input wire [64*N-1:0] work, waiting,
    input wire [63:0] cycles, stalls, full_cycles, out_stalls
);
    logic [79:0] tasks [0:65535];
    logic [47:0] results [0:65535];
    // 用幀序號標記集合。硬重置不清 RAM 或序號，避免舊幀被誤認為新結果。
    integer dispatched [0:65535], seen [0:65535];
    integer frame = 0, pixels = 0, sent = 0, returned = 0, writes = 0;
    integer next_pixels = 0;
    integer total = 0, finished = 0, seed, id, k, q;
    longint unsigned ticks, stalled, deadline;
    longint unsigned working [0:N-1], blocked [0:N-1];
    integer counts [0:N-1], current [0:N-1], owner [0:65535];
    integer dispatch, priority_lane, lane, winner, job_sum, occupied, collisions, simultaneous;
    integer previous_id, previous_cycle, last_issue;
    logic [N-1:0] held, expected_valid, expected_ready;
    logic [47:0] front;
    bit expected_mode;
    string image, injection;
    logic [79:0] last_task, held_task;
    logic [47:0] last_result;
    logic [31:0] value;
    bit holding, active, complete, failed;
    wire issue = |(lane_valid & lane_ready);
    wire deliver = |(result_valid & result_ready);
    wire push = arb_valid && arb_ready;
    wire pop = head_valid && head_ready;

    task automatic fail(input string reason, input logic [79:0] expected, actual);
        if (failed) wait (1'b0);
        failed = 1;
        $display("FAIL suite=system reason=%s version=S1.0-RC1-rev3 seed=%0d frame=%0d case=%s cycle=%0d id=%0d lane=%0d expected=%h actual=%h", reason, seed, frame, image, ticks, id, lane, expected, actual);
        $display("task_expected=%h task_actual=%h core_result=%h addr=%h task_vr=%b result_vr=%b arb_vr=%b head_vr=%b q=%0d issued=%0d completed=%0d",
                 tasks[id], last_task, last_result, bram_addr, {task_valid,task_ready},
                 {result_valid,result_ready}, {arb_valid,arb_ready}, {head_valid,head_ready}, occupancy, issued, completed);
        $display("ready/computing/valid=%b reset_n=%b", {lane_ready,computing,result_valid},rst_n);
        $display("N=%0d D=%0d mode=%b previous_write=%0d previous_cycle=%0d grants=%b/%b",N,D,dynamic_mode,previous_id,previous_cycle,lane_valid,result_ready);
        if ($test$plusargs("MATRIX") || $test$plusargs("LONG_SEED"))
            $display("Replay the command in the run log for this configuration");
        else $display("Replay: python scripts/verify/run.py sim --suite system --seed %0d %s (INJECT=%s, see report.json)", seed, $test$plusargs("LONG") ? "--long" : "", injection);
        @(negedge clk);
        $display("AFTER task=%h result=%h head=%h addr=%h write=%b issued=%0d completed=%0d",
                 task_data,result_data,head_data,bram_addr,bram_en,issued,completed);
        $fatal(1, "system monitor stopped");
    endtask

    task automatic load_frame(input string name, input integer size, limit);
        image = name;
        next_pixels = size;
        deadline = 1024 + 64'd1 * size * (32 * (limit + 1) + 128);
        $readmemh({"vectors/",name,"/task.hex"}, tasks, 0, size-1);
        $readmemh({"vectors/",name,"/result.hex"}, results, 0, size-1);
    endtask

    // 正緣先取握手與資料，等非阻塞賦值生效後才核對硬體統計。
    always @(posedge clk) begin
        if (!rst_n) begin
            active = 0;
            holding = 0;
            complete = 0;
            #1;
            if ({busy,done,all_issued,issued,completed,cycles,jobs,work,waiting,stalls,
                 full_cycles,out_stalls,occupancy,result_valid,head_valid} !== '0)
                fail("RESET",0,1);
        end else begin
            if (stream_valid !== 0 || bram_en !== pop || bram_we !== (pop ? 4'hf : 4'h0))
                fail("OUTPUT_ENABLE",pop,bram_en);
            if (!busy && (issue || deliver || push || pop || task_valid || head_valid || result_valid))
                fail("EXTRA_EVENT",0,1);
            if (start) begin
                pixels = next_pixels;
                if (active || !pixels) fail("UNEXPECTED_START",0,1);
                frame = frame + 1;
                active = 1;
                complete = 0;
                sent = 0;
                returned = 0;
                writes = 0;
                q = 0;
                ticks = 0;
                dispatch = 0;
                priority_lane = 0;
                previous_id = -1;
                previous_cycle = 0;
                held = 0;
                collisions = 0;
                simultaneous = 0;
                for (int i=0; i<N; i++) begin
                    counts[i] = 0;
                    working[i] = 0;
                    blocked[i] = 0;
                    current[i] = -1;
                end
                stalled = 0;
                holding = 0;
                $display("START frame=%0d case=%s pixels=%0d dynamic=%b",frame,image,pixels,dynamic_mode);
            end else if (active) begin
                ticks = ticks + 1;
                if (ticks > deadline) fail("TIMEOUT",deadline,ticks);
                if (dynamic_mode !== expected_mode) fail("MODE",expected_mode,dynamic_mode);
                if (task_valid && !task_ready) stalled = stalled + 1;
                if (fifo_full !== 0 || head_ready !== 1 || arb_ready !== 1)
                    fail("UNEXPECTED_BACKPRESSURE",0,1);
                if (head_valid !== (q != 0)) fail("FIFO_VALID",q!=0,head_valid);
                if (holding && (!task_valid || held_task !== task_data))
                    fail("TASK_STABILITY",held_task,task_data);
                holding = task_valid && !task_ready;
                held_task = task_data;
                // Model each lane independently. The two round-robin pointers advance
                // only on their own transfers and never depend on DUT selectors.
                expected_valid = 0;
                expected_ready = 0;
                if (task_valid) begin
                    if (!expected_mode) expected_valid[sent%N] = 1;
                    else for (int j=0; j<N; j++) begin
                        if (!expected_valid && lane_ready[(dispatch+j)%N])
                            expected_valid[(dispatch+j)%N] = 1;
                    end
                end
                if (lane_valid !== expected_valid || issue !== (task_valid && task_ready))
                    fail("DISPATCH",expected_valid,lane_valid);
                winner = -1;
                for (int j=0; j<N; j++) begin
                    lane = (priority_lane+j)%N;
                    if (computing[lane]) working[lane]++;
                    if (held[lane] && !result_valid[lane]) fail("DROPPED_VALID",1,0);
                    if (result_valid[lane]) begin
                        id = current[lane];
                        last_result = result_data[48*lane+:48];
                        if (id < 0 || dispatched[id] !== frame || last_result !== results[id])
                            fail("CORE",results[id],last_result);
                        if (winner < 0) winner = lane;
                        if (!result_ready[lane]) blocked[lane]++;
                    end
                    if (lane_valid[lane] && lane_ready[lane]) begin
                        id = sent;
                        last_task = lane_data[80*lane+:80];
                        if (sent >= pixels || task_data !== tasks[id]) fail("TASK",tasks[id],task_data);
                        if (current[lane] != -1 || last_task !== tasks[id]) fail("LANE",tasks[id],last_task);
                        dispatched[id] = frame;
                        owner[id] = lane;
                        current[lane] = id;
                        counts[lane]++;
                        dispatch = (lane+1)%N;
                        last_issue = ticks;
                        if (N > 1 || id == 0 || id == pixels-1)
                            $display("ISSUE frame=%0d cycle=%0d lane=%0d task=%h",frame,ticks,lane,last_task);
                        sent++;
                    end
                end
                held = result_valid & ~result_ready;
                if ($countones(result_valid) > 1) begin
                    collisions++;
                    $display("CONFLICT frame=%0d cycle=%0d valid=%b ready=%b data=%h",frame,ticks,result_valid,result_ready,result_data);
                end
                if (push && pop) simultaneous++;
                if (winner >= 0) expected_ready[winner] = 1;
                if (result_ready !== expected_ready || deliver !== push || push !== (winner >= 0))
                    fail("ARBITRATION",expected_ready,result_ready);
                if (push) begin
                    lane = winner;
                    id = current[lane];
                    if (arb_data !== results[id]) fail("ARBITER",results[id],arb_data);
                    current[lane] = -1;
                    priority_lane = (lane+1)%N;
                    if (N > 1 || id == 0 || id == pixels-1)
                        $display("PUSH frame=%0d cycle=%0d lane=%0d result=%h",frame,ticks,lane,arb_data);
                    returned++;
                    q++;
                end
                if (pop) begin
                    id = head_data[47:16];
                    // The sink is always ready, so only the previous push can retire.
                    if (head_data !== front) fail("FIFO",front,head_data);
                    lane = owner[id];
                    if (bram_addr !== id || bram_wdata !== {16'b0,head_data[15:0]})
                        fail("BRAM",{id[15:0],16'b0,head_data[15:0]},{bram_addr,bram_wdata});
                    value = bram_wdata;
                    // 故障只改監測器看到的副本，保持 DUT 與實際寫入資料不變。
                    if (injection == "DUPLICATE_ID" && id == 1) id = 0;
                    if (injection == "ID_RANGE") id = pixels;
                    if (injection == "VALUE_MISMATCH") value = value ^ 1;
                    if (id < 0 || id >= pixels) fail("ID_RANGE",pixels-1,id);
                    if (dispatched[id] !== frame) fail("NOT_ISSUED",frame,dispatched[id]);
                    if (seen[id] === frame) fail("DUPLICATE_ID",writes,id);
                    if (value !== results[id][15:0]) fail("VALUE_MISMATCH",results[id][15:0],value);
                    if (!(injection == "MISSING_ID" && id == pixels-1)) seen[id] = frame;
                    previous_id = id;
                    previous_cycle = ticks;
                    if (N > 1 || id == 0 || id == pixels-1)
                        $display("WRITE frame=%0d cycle=%0d id=%0d addr=%h data=%h",frame,ticks,id,bram_addr,value);
                    writes = writes + 1;
                    q = q - 1;
                end
                if (push) front = arb_data;
            end else if (busy) fail("UNEXPECTED_BUSY",0,1);

            #1;
            // 負測只遮住監測器的完成通知，繼續使用正常的逐拍 watchdog。
            // AXI 在本拍收齊位址和資料後，軟重置可先拉低組合 ready。
            // 等下一個重置緣再檢查清零，這段期間不套用核心的 one-hot 條件。
            if (rst_n && (active || complete) && !(done && injection == "TIMEOUT")) begin
                job_sum = 0;
                occupied = q;
                for (int i=0; i<N; i++) begin
                    lane = i;
                    job_sum += counts[i];
                    if (jobs[32*i+:32] !== counts[i]) fail("JOBS",counts[i],jobs[32*i+:32]);
                    if (work[64*i+:64] !== working[i]) fail("WORK",working[i],work[64*i+:64]);
                    if (waiting[64*i+:64] !== blocked[i]) fail("WAIT",blocked[i],waiting[64*i+:64]);
                    if ($onehot({lane_ready[i],computing[i],result_valid[i]}) !== 1'b1 ||
                        (current[i] >= 0) !== !lane_ready[i]) fail("STATE",current[i],lane_ready[i]);
                    occupied += computing[i] + result_valid[i];
                    if (active && done) begin
                        if (working[i]+blocked[i]+counts[i] > ticks) fail("IDLE",ticks,working[i]);
                        $display("LANE frame=%0d lane=%0d jobs=%0d work=%0d wait=%0d",frame,i,counts[i],working[i],blocked[i]);
                    end
                end
                if ({issued,completed} !== {sent,writes} || job_sum != sent || writes > sent || sent > pixels)
                    fail("COUNTS",{sent,writes},{issued,completed});
                if (cycles !== ticks || stalls !== stalled || full_cycles !== 0 || out_stalls !== 0)
                    fail("STATISTICS",ticks,cycles);
                if (occupancy !== q || q < 0 || q > 1 || sent-writes !== occupied)
                    fail("CONSERVATION",sent-writes,occupied);
                if (all_issued !== (sent == pixels) || busy !== (writes < pixels) ||
                    done !== (writes == pixels)) fail("FRAME_STATE",writes==pixels,done);
                if (active && done) begin
                    for (k=0; k<pixels; k=k+1)
                        if (seen[k] !== frame) begin
                            id = k;
                            fail("MISSING_ID",frame,seen[k]);
                        end
                    if (returned != pixels || occupied != 0) fail("FINAL",pixels,returned);
                    active = 0;
                    complete = 1;
                    finished = finished + 1;
                    total = total + writes;
                    $display("DONE frame=%0d case=%s writes=%0d cycles=%0d stalls=%0d collision=%0d simultaneous=%0d drain=%0d",
                             frame,image,writes,ticks,stalled,collisions,simultaneous,ticks-last_issue);
                end
            end
        end
    end
endmodule
