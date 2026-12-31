`timescale 1ns/1ps
// C03-C04: RC1 I4.7, I5.3. One grant per successful handshake.
module result_arbiter #(parameter integer NUM_CORES=4)(
 input wire clk,rst_n,start,
 input wire [NUM_CORES-1:0] core_result_valid,
 output reg [NUM_CORES-1:0] core_result_ready,
 input wire [48*NUM_CORES-1:0] core_result_data,
 output reg arb_valid, input wire arb_ready, output reg [47:0] arb_data
);
 localparam SW=NUM_CORES<=1?1:$clog2(NUM_CORES);
 reg [SW-1:0] rr_ptr,locked_sel,selected;
 reg locked,found;
 integer i,idx;
 generate if (NUM_CORES!=1 && NUM_CORES!=2 && NUM_CORES!=4) begin: bad_n
  initial $fatal(1,"Unsupported NUM_CORES");
 end endgenerate
 always @* begin
  core_result_ready=0; arb_valid=0; arb_data=0;
  selected=0; found=0; idx=0; i=0;
  if (rst_n && !start) begin
   if (locked) begin selected=locked_sel; found=core_result_valid[locked_sel]; end
   else for(i=0;i<NUM_CORES;i=i+1) begin
    idx=rr_ptr+i; if(idx>=NUM_CORES) idx=idx-NUM_CORES;
    if(!found && core_result_valid[idx]) begin selected=idx; found=1; end
   end
   if(found) begin
    arb_valid=1; arb_data=core_result_data[selected*48+:48];
    core_result_ready[selected]=arb_ready;
   end
  end
 end
 always @(posedge clk) begin
  if(!rst_n || start) begin rr_ptr<=0; locked<=0; locked_sel<=0; end
  else if(arb_valid && arb_ready) begin
   locked<=0; rr_ptr<=selected==NUM_CORES-1?0:selected+1'b1;
  end else if(arb_valid) begin locked<=1; locked_sel<=selected; end
 end
endmodule
