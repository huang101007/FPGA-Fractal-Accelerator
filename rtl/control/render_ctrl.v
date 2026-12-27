`timescale 1ns / 1ps
// Only the final sink handshake retires a pixel.
module render_ctrl #(
    parameter integer NUM_CORES = 4
) (
    input wire clk,
    rst_n,
    start,
    input wire [31:0] total_pixels,  // 總像素數量

    // Scheduler 輸入端 Handshake
    input wire task_valid,
    task_ready,

    // Scheduler 與各 Core 之間的任務 Handshake
    input wire [NUM_CORES-1:0] core_task_valid,
    core_task_ready,
    // 各 Core 的運算狀態與結果 Handshake
    input wire [NUM_CORES-1:0] core_computing,
    core_result_valid,
    core_result_ready,

    // FIFO 狀態與最終輸出端 Handshake
    input  wire fifo_full,
    head_valid,
    head_ready,
    // Rendering status
    output reg  busy,
    done,
    all_issued,

    // 已分派、已交付的像素數量
    output reg [31:0] issued_pixels,
    completed_pixels,

    // 整體效能統計
    output reg [63:0] cycle_count,
    sched_stalls,
    fifo_full_cycles,
    out_stalls,

    // 各 Core 的運算週期、等待輸出週期、接收任務數
    output reg [64*NUM_CORES-1:0] core_work_cycles,
    core_wait_cycles,
    output reg [32*NUM_CORES-1:0] core_jobs
);

    // 哪些 Core 成功接收任務（逐位元 AND）
    wire [NUM_CORES-1:0] issue = core_task_valid & core_task_ready;

    // 最終接收端成功接收一筆像素結果
    wire commit = head_valid && head_ready;

    reg [31:0] frame_pixels;  // 鎖存當前影像的總像素數
    integer i;

    always @(posedge clk) begin

        // Reset or initialize a new frame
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

            // Total rendering cycles
            cycle_count <= cycle_count + 1'b1;

            // 任一 Core 成功接收任務
            if (|issue) begin
                issued_pixels <= issued_pixels + 1'b1;

                // 最後一個任務成功分派（比較更新前的數值）
                if (issued_pixels == frame_pixels - 1'b1) all_issued <= 1;
            end
            // 最終接收端成功接收像素結果
            if (commit) begin
                completed_pixels <= completed_pixels + 1'b1;

                // 最後一個像素完成交付，結束渲染
                if (completed_pixels == frame_pixels - 1'b1) begin
                    busy <= 0;
                    done <= 1;
                end
            end

            // Scheduler 無法接收上游任務
            if (task_valid && !task_ready) sched_stalls <= sched_stalls + 1'b1;

            // FIFO 處於滿載狀態
            if (fifo_full) fifo_full_cycles <= fifo_full_cycles + 1'b1;

            // 最終接收端尚未準備好接收結果
            if (head_valid && !head_ready) out_stalls <= out_stalls + 1'b1;

            // Per-core performance counters
            for (i = 0; i < NUM_CORES; i = i + 1) begin

                // Core i 成功接收任務
                if (issue[i]) core_jobs[32*i+:32] <= core_jobs[32*i+:32] + 1'b1;

                // Core i 正在運算
                if (core_computing[i])
                    core_work_cycles[64*i+:64] <= core_work_cycles[64*i+:64] + 1'b1;

                // Core i 已算完，但下游尚未接收（Backpressure）
                if (core_result_valid[i] && !core_result_ready[i])
                    core_wait_cycles[64*i+:64] <= core_wait_cycles[64*i+:64] + 1'b1;
            end
        end
    end
endmodule
