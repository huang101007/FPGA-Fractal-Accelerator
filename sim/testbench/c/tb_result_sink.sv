`timescale 1ns/1ps
module tb_result_sink;
 reg clk=0,rst_n=0,head_valid=0,m_axis_tready=0;
 reg [47:0] head_data=0;
 reg [31:0] total_pixels=0,completed_pixels=0;
 wire head_ready,bram_en,m_axis_tlast,m_axis_tvalid;
 wire [3:0] bram_we; wire [15:0] bram_addr; wire [31:0] bram_wdata;
 wire [63:0] m_axis_tdata; wire [7:0] m_axis_tkeep;
 result_sink dut(.*);
 always #5 clk=~clk;
 reg [31:0] mem[0:65535]; bit seen[0:65535];
 integer writes=0,negative_hits=0,all_writes=0,i;
 task automatic step(input bit v,input integer id,input [15:0] n,input bit negative=0);
  begin
   @(negedge clk); head_valid=v; head_data={id[31:0],n};
   @(posedge clk);
   if(head_ready!==rst_n || {m_axis_tvalid,m_axis_tlast,m_axis_tkeep,m_axis_tdata}!==0) $fatal(1,"FAIL C07 interface");
   if(bram_en!==(v&&rst_n) || bram_we!==((v&&rst_n)?4'hf:4'h0)) $fatal(1,"FAIL C07 write enable");
   if(v&&rst_n) begin
    if(head_data[47:16]>=total_pixels) begin
     if(!negative) $fatal(1,"FAIL C07 unexpected raw ID=%0d P=%0d",id,total_pixels);
     negative_hits=negative_hits+1; $display("EXPECTED_REJECT raw_id=%0d P=%0d truncated=%0d",id,total_pixels,bram_addr);
    end else begin
     if(negative || seen[id] || bram_addr!==id[15:0] || bram_wdata!=={16'b0,n}) $fatal(1,"FAIL C07 address/data id=%0d",id);
     seen[id]=1; mem[bram_addr]=bram_wdata; writes=writes+1; all_writes=all_writes+1;
    end
   end else if(negative) $fatal(1,"FAIL negative stimulus not exercised");
   #1; completed_pixels=writes;
  end
 endtask
 task automatic new_frame(input integer p);
  begin
   @(negedge clk); head_valid=0; total_pixels=p; completed_pixels=0; writes=0;
   for(i=0;i<65536;i=i+1) seen[i]=0;
  end
 endtask
 initial begin
  repeat(2) @(posedge clk); step(1,0,9);
  @(negedge clk); rst_n=1; head_valid=0;
  new_frame(3); step(1,2,7); step(1,0,3); step(1,1,5); step(0,0,0);
  if(writes!=3 || mem[0]!==32'd3 || mem[1]!==32'd5 || mem[2]!==32'd7) $fatal(1,"FAIL C07 readback");
  new_frame(1); step(1,0,16'hffff); step(0,0,0); if(writes!=1) $fatal(1,"FAIL C07 single");
  new_frame(65536); step(1,65535,42); step(1,0,1); step(0,0,0);
  if(mem[65535]!==32'd42 || writes!=2) $fatal(1,"FAIL C07 max ID");
  // Maximum-ID test is a partial frame; discard it with reset.
  @(negedge clk); rst_n=0; head_valid=0; repeat(2) @(posedge clk);
  @(negedge clk); rst_n=1;
  new_frame(3); step(1,65536,9,1); step(0,0,0); // monitor catches before truncation; invalid frame discarded
  @(negedge clk); rst_n=0; head_valid=0; step(1,0,99); step(0,0,0);
  @(negedge clk); rst_n=1; new_frame(1); step(1,0,4); repeat(8) step(0,0,0);
  if(writes!=1 || negative_hits!=1 || all_writes!=7) $fatal(1,"FAIL C07 counts");
  $display("PASS suite=c case=C07 seed=N/A expected=7 observed=%0d errors=0 negative_monitor_hits=%0d",all_writes,negative_hits); $finish;
 end
 initial begin #100000; $fatal(1,"FAIL sink timeout"); end
endmodule
