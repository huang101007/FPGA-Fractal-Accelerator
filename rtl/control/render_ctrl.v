`timescale 1ns / 1ps
// 從派工到交付分開計數。最後一筆派出後，Core 和 FIFO 仍可能留有結果。
module render_ctrl #(
    parameter integer NUM_CORES = 4
) (
    input wire clk,
    input wire rst_n,
    input wire start,
    input wire [31:0] total_pixels,  // 總像素數量

    // Scheduler 輸入端 Handshake
    input wire task_valid,
    input wire task_ready,

    // Scheduler 與各 Core 之間的任務 Handshake
    input wire [NUM_CORES-1:0] core_task_valid,
    input wire [NUM_CORES-1:0] core_task_ready,
    // 各 Core 的運算狀態與結果 Handshake
    input wire [NUM_CORES-1:0] core_computing,
    input wire [NUM_CORES-1:0] core_result_valid,
    input wire [NUM_CORES-1:0] core_result_ready,

    // FIFO 狀態與最終輸出端 Handshake
    input  wire fifo_full,
    input  wire head_valid,
    input  wire head_ready,
    // Rendering status
    output reg  busy,
    output reg  done,
    output reg  all_issued,

    // 已分派、已交付的像素數量
    output reg [31:0] issued_pixels,
    output reg [31:0] completed_pixels,

    // 整體效能統計
    output reg [63:0] cycle_count,
    output reg [63:0] sched_stalls,
    output reg [63:0] fifo_full_cycles,
    output reg [63:0] out_stalls,

    // 各 Core 的運算週期、等待輸出週期、接收任務數
    output reg [64*NUM_CORES-1:0] core_work_cycles,
    output reg [64*NUM_CORES-1:0] core_wait_cycles,
    output reg [32*NUM_CORES-1:0] core_jobs
);

    // 哪些 Core 成功接收任務（逐位元 AND）
    wire [NUM_CORES-1:0] issue = core_task_valid & core_task_ready;

    // 最終接收端成功接收一筆像素結果
    wire commit = head_valid && head_ready;

    reg [31:0] frame_pixels;  // 鎖存當前影像的總像素數
    integer i;

    always @(posedge clk) begin

        // Start 當拍鎖存本幀大小並清零。下一拍才計時，最後一次 commit 當拍也計入。
        if (!rst_n || start) begin
            busy <= rst_n && start;
            frame_pixels <= rst_n ? total_pixels : 0;

            // 清除渲染狀態與像素計數
            done <= 0;
            all_issued <= 0;
            issued_pixels <= 0;
            completed_pixels <= 0;

            // 清除整體效能統計
            cycle_count <= 0;
            sched_stalls <= 0;
            fifo_full_cycles <= 0;
            out_stalls <= 0;

            // 清除各 Core 的效能統計
            core_work_cycles <= 0;
            core_wait_cycles <= 0;
            core_jobs <= 0;

        end else if (busy) begin

            // busy 清除後，done 與統計值保持到下一次 Start 或 Reset。
            cycle_count <= cycle_count + 1'b1;

            // Scheduler 每拍最多派一筆，因此 reduction OR 就能判斷是否加一。
            if (|issue) begin
                issued_pixels <= issued_pixels + 1'b1;

                // 最後一個任務成功分派（比較更新前的數值）
                if (issued_pixels == frame_pixels - 1'b1)
                    all_issued <= 1;
            end

            // 同一拍可以同時 issue 和 commit，兩個 if 必須各自判斷。
            if (commit) begin
                completed_pixels <= completed_pixels + 1'b1;

                // 最後一個像素完成交付，結束渲染
                if (completed_pixels == frame_pixels - 1'b1) begin
                    busy <= 0;
                    done <= 1;
                end
            end

            // 三種停頓可同時發生。各自統計週期數，不能相加推算總耗時。
            if (task_valid && !task_ready)
                sched_stalls <= sched_stalls + 1'b1;

            // FIFO 處於滿載狀態
            if (fifo_full)
                fifo_full_cycles <= fifo_full_cycles + 1'b1;

            // 最終接收端尚未準備好接收結果
            if (head_valid && !head_ready)
                out_stalls <= out_stalls + 1'b1;

            // 每個 Core 的欄位連續排列，Core 0 在最低位。例：Core 1 的 jobs 在 [63:32]。
            for (i = 0; i < NUM_CORES; i = i + 1) begin

                // Core i 成功接收任務
                if (issue[i])
                    core_jobs[32*i +: 32] <= core_jobs[32*i +: 32] + 1'b1;

                // Core i 正在運算
                if (core_computing[i])
                    core_work_cycles[64*i +: 64] <= core_work_cycles[64*i +: 64] + 1'b1;

                // Core i 已算完，但下游尚未接收（Backpressure）
                if (core_result_valid[i] && !core_result_ready[i])
                    core_wait_cycles[64*i +: 64] <= core_wait_cycles[64*i +: 64] + 1'b1;
            end
        end
    end
endmodule
