`timescale 1ns/1ps
// Transport-only: independent held-valid lanes; no Mandelbrot calculation.
module stub_result_sources #(parameter N=4)(
 input wire clk,rst_n,start,input wire [31:0] total_pixels,seed,
 input wire [N-1:0] core_result_ready,
 output reg [N-1:0] core_result_valid,
 output reg [48*N-1:0] core_result_data
);
 integer next_index[0:N-1]; reg [31:0] rng[0:N-1];
 integer i; reg [31:0] id;
 function automatic [31:0] next_rng(input [31:0] x);
  reg [31:0] y; begin y=x^(x<<13); y=y^(y>>17); next_rng=y^(y<<5); end
 endfunction
 function automatic [15:0] payload(input [31:0] v,input [31:0] s);
  payload=(v*17+s*3+1)&16'hffff;
 endfunction
 always @(posedge clk) begin
  if(!rst_n) begin
   core_result_valid<=0; core_result_data<=0;
   for(i=0;i<N;i=i+1) begin next_index[i]<=i; rng[i]<=i+1; end
  end else if(start) begin
   core_result_valid<=0;
   for(i=0;i<N;i=i+1) begin next_index[i]<=i; rng[i]<=seed+97*(i+1); end
  end else for(i=0;i<N;i=i+1) begin
   rng[i]<=next_rng(rng[i]);
   if(core_result_valid[i]) begin
    if(core_result_ready[i]) begin core_result_valid[i]<=0; next_index[i]<=next_index[i]+N; end
   end else if(next_index[i]<total_pixels && (rng[i][1:0]!=0)) begin
    id=total_pixels-1-next_index[i];
    core_result_data[i*48+:48]<={id,payload(id,seed)};
    core_result_valid[i]<=1;
   end
  end
 end
endmodule
