`timescale 1ns/1ps
// C05-C06: RC1 I4.8, I5.3. Full cannot push even with pop.
module result_fifo #(parameter integer FIFO_DEPTH=64)(
 input wire clk,rst_n,arb_valid, output wire arb_ready,
 input wire [47:0] arb_data, output wire head_valid,
 input wire head_ready, output wire [47:0] head_data, output wire fifo_full
);
 localparam PW=FIFO_DEPTH<=1?1:$clog2(FIFO_DEPTH);
 reg [47:0] mem [0:FIFO_DEPTH-1];
 reg [PW-1:0] wr_ptr,rd_ptr;
 reg [PW:0] count;
 wire push=arb_valid && arb_ready;
 wire pop=head_valid && head_ready;
 generate if(FIFO_DEPTH<2 || FIFO_DEPTH>1024 || (FIFO_DEPTH & (FIFO_DEPTH-1))!=0) begin: bad_depth
  initial $fatal(1,"Unsupported FIFO_DEPTH");
 end endgenerate
 assign arb_ready=rst_n && count<FIFO_DEPTH;
 assign head_valid=rst_n && count!=0;
 assign fifo_full=rst_n && count==FIFO_DEPTH;
 assign head_data=head_valid?mem[rd_ptr]:48'b0;
 always @(posedge clk) begin
  if(!rst_n) begin wr_ptr<=0; rd_ptr<=0; count<=0; end
  else begin
   if(push) begin mem[wr_ptr]<=arb_data; wr_ptr<=wr_ptr+1'b1; end
   if(pop) rd_ptr<=rd_ptr+1'b1;
   case({push,pop})
    2'b10: count<=count+1'b1;
    2'b01: count<=count-1'b1;
    default: count<=count;
   endcase
  end
 end
endmodule
