`timescale 1ns/1ps
// C08: real arbiter/FIFO/sink, stub results only, U=0.
module tb_dataflow;
 localparam N=4,D=64,P=50000;
 reg clk=0,rst_n=0,start=0,m_axis_tready=0;
 reg [31:0] total_pixels=0,completed_pixels=0,seed=7;
 wire [N-1:0] core_result_valid,core_result_ready;
 wire [48*N-1:0] core_result_data;
 wire arb_valid,arb_ready,head_valid,head_ready,fifo_full;
 wire [47:0] arb_data,head_data;
 wire bram_en,m_axis_tlast,m_axis_tvalid; wire [3:0] bram_we;
 wire [15:0] bram_addr; wire [31:0] bram_wdata; wire [63:0] m_axis_tdata; wire [7:0] m_axis_tkeep;
 stub_result_sources #(.N(N)) src(.*);
 result_arbiter #(.NUM_CORES(N)) arb(.*);
 result_fifo #(.FIFO_DEPTH(D)) fifo(.*);
 result_sink sink(.*);
 always #5 clk=~clk;
 bit lane_seen[0:P-1],push_seen[0:P-1],pop_seen[0:P-1],write_seen[0:P-1];
 reg [31:0] mem[0:P-1]; reg [47:0] queue[$],tmp;
 integer lane_count,push_count,pop_count,write_count,grand_total=0,frame,cycle,i,id,grants,highwater,competition;
 reg [47:0] lane_word; bit live=0;
 function automatic [15:0] expected(input integer k);
  expected=(k*17+seed*3+1)&16'hffff;
 endfunction
 task automatic check_edge;
  begin
   @(posedge clk); cycle=cycle+1; grants=0;
   if($countones(core_result_valid)>1) competition=competition+1;
   if(arb_ready!==1 || fifo_full!==0 || head_ready!==1) $fatal(1,"FAIL C08 unexpected U0 stall frame=%0d cycle=%0d",frame,cycle);
   if(head_valid!==(queue.size()!=0)) $fatal(1,"FAIL C08 head valid");
   if(head_valid && head_ready) begin
    if(queue.size()==0) $fatal(1,"FAIL C08 underflow");
    tmp=queue.pop_front(); if(tmp!==head_data) $fatal(1,"FAIL C08 FIFO order");
    id=head_data[47:16];
    if(id<0 || id>=P) $fatal(1,"FAIL C08 pop range id=%0d",id);
    if(pop_seen[id] || head_data[15:0]!==expected(id)) $fatal(1,"FAIL C08 pop id=%0d",id);
    pop_seen[id]=1; pop_count=pop_count+1;
    if(bram_en!==1 || bram_we!==4'hf || bram_addr!==id[15:0] || bram_wdata!=={16'b0,expected(id)} || write_seen[id]) $fatal(1,"FAIL C08 write frame=%0d id=%0d",frame,id);
    write_seen[id]=1; mem[bram_addr]=bram_wdata; write_count=write_count+1;
   end else if(bram_en!==0 || bram_we!==0) $fatal(1,"FAIL C08 unexpected write");
   for(i=0;i<N;i=i+1) if(core_result_valid[i] && core_result_ready[i]) begin
    grants=grants+1; lane_word=core_result_data[i*48+:48]; id=lane_word[47:16];
    if(id<0 || id>=P) $fatal(1,"FAIL C08 lane range id=%0d",id);
    if(lane_seen[id] || lane_word[15:0]!==expected(id) || lane_word!==arb_data) $fatal(1,"FAIL C08 lane frame=%0d id=%0d lane=%0d",frame,id,i);
    lane_seen[id]=1; lane_count=lane_count+1;
   end
   if(grants!==((arb_valid&&arb_ready)?1:0)) $fatal(1,"FAIL C08 grant conservation");
   if(arb_valid&&arb_ready) begin
    id=arb_data[47:16]; if(id<0 || id>=P) $fatal(1,"FAIL C08 push range");
    if(push_seen[id] || !lane_seen[id] || arb_data[15:0]!==expected(id)) $fatal(1,"FAIL C08 push id=%0d",id);
    push_seen[id]=1; push_count=push_count+1; queue.push_back(arb_data);
   end
   if(queue.size()>highwater) highwater=queue.size();
   if(lane_count!=push_count || pop_count!=write_count || push_count-pop_count!=queue.size() || queue.size()>1) $fatal(1,"FAIL C08 conservation");
   #1; completed_pixels=write_count;
   if(fifo.count!==queue.size()) $fatal(1,"FAIL C08 occupancy");
  end
 endtask
 task automatic run_frame(input integer f,input integer sd);
  begin
   @(negedge clk); frame=f; seed=sd; total_pixels=P; completed_pixels=0; start=1;
   lane_count=0;push_count=0;pop_count=0;write_count=0;cycle=0;highwater=0;competition=0;queue.delete();
   for(i=0;i<P;i=i+1) begin lane_seen[i]=0;push_seen[i]=0;pop_seen[i]=0;write_seen[i]=0; end
   @(posedge clk); if(bram_en!==0 || arb_valid!==0) $fatal(1,"FAIL C08 start");
   @(negedge clk); start=0;
   while(write_count<P) begin check_edge(); if(cycle>10*P) $fatal(1,"FAIL C08 watchdog frame=%0d",f); end
   repeat(8) check_edge();
   for(i=0;i<P;i=i+1) if(!lane_seen[i]||!push_seen[i]||!pop_seen[i]||!write_seen[i]||mem[i]!=={16'b0,expected(i)}) $fatal(1,"FAIL C08 missing/wrong frame=%0d id=%0d",f,i);
   if(lane_count!=P||push_count!=P||pop_count!=P||write_count!=P||queue.size()!=0||competition==0) $fatal(1,"FAIL C08 totals/competition");
   grand_total=grand_total+write_count;
   $display("PASS suite=c case=C08_frame%0d seed=%0d expected=%0d observed=%0d errors=0 max_q=%0d competition=%0d",f,sd,P,write_count,highwater,competition);
  end
 endtask
 initial begin
  repeat(2) @(posedge clk); @(negedge clk); rst_n=1;
  run_frame(0,7);run_frame(1,42);run_frame(2,2026);
  if(grand_total!=3*P) $fatal(1,"FAIL C08 aggregate");
  $display("PASS suite=c case=C08_transport seed=7,42,2026 expected=150000 observed=%0d errors=0",grand_total); $finish;
 end
 initial begin #20000000; $fatal(1,"FAIL C08 timeout"); end
endmodule
