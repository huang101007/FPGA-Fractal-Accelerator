`timescale 1ns/1ps
// C07 baseline only; C12 DMA is intentionally not implemented.
module result_sink #(parameter integer USE_DMA=0)(
 input wire clk,rst_n,head_valid, output wire head_ready,
 input wire [47:0] head_data,
 input wire [31:0] total_pixels,completed_pixels,
 output wire bram_en, output wire [3:0] bram_we,
 output wire [15:0] bram_addr, output wire [31:0] bram_wdata,
 output wire [63:0] m_axis_tdata, output wire [7:0] m_axis_tkeep,
 output wire m_axis_tlast,m_axis_tvalid, input wire m_axis_tready
);
 generate if(USE_DMA!=0) begin: unsupported_dma
  initial $fatal(1,"Only USE_DMA=0 is supported until C12");
 end endgenerate
 assign head_ready=rst_n && USE_DMA==0;
 assign bram_en=head_valid && head_ready;
 assign bram_we=bram_en?4'hf:4'h0;
 assign bram_addr=head_data[31:16];
 assign bram_wdata={16'b0,head_data[15:0]};
 assign m_axis_tdata=0; assign m_axis_tkeep=0;
 assign m_axis_tlast=0; assign m_axis_tvalid=0;
 // Raw ID bounds are checked in the TB monitor before address truncation.
endmodule
