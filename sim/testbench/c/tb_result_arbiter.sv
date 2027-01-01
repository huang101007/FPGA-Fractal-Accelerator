`timescale 1ns/1ps
module arb_case #(parameter N=4)(output reg done=0);
 reg clk=0,rst_n=0,start=0,arb_ready=0;
 reg [N-1:0] core_result_valid=0;
 reg [48*N-1:0] core_result_data=0;
 wire [N-1:0] core_result_ready;
 wire arb_valid; wire [47:0] arb_data;
 result_arbiter #(.NUM_CORES(N)) dut(.*);
 always #5 clk=~clk;
 integer ptr=0,hold_lane=-1,winner,i,k,idx,got,seed,s,run,stall;
 integer count[0:N-1],waits[0:N-1],max_wait;
 reg [31:0] rng;
 reg [47:0] held_data;
 function automatic [31:0] next_rng(input [31:0] x);
  reg [31:0] y; begin y=x^(x<<13); y=y^(y>>17); next_rng=y^(y<<5); end
 endfunction
 task automatic check_edge;
  integer j,l;
  begin
   @(posedge clk);
   winner=hold_lane;
   if(winner<0) for(j=0;j<N;j=j+1) begin l=(ptr+j)%N; if(winner<0 && core_result_valid[l]) winner=l; end
   if(arb_valid !== (winner>=0)) $fatal(1,"FAIL arb N=%0d valid",N);
   for(j=0;j<N;j=j+1) if(core_result_ready[j] !== (winner==j && arb_ready)) $fatal(1,"FAIL arb ready N=%0d lane=%0d",N,j);
   if(winner>=0) begin
    if(arb_data !== core_result_data[winner*48+:48]) $fatal(1,"FAIL arb payload N=%0d lane=%0d",N,winner);
    if(hold_lane>=0 && arb_data!==held_data) $fatal(1,"FAIL arb stall changed");
    if(arb_ready) begin ptr=(winner+1)%N; hold_lane=-1; end
    else begin hold_lane=winner; held_data=arb_data; end
   end
  end
 endtask
 task automatic reset_model;
  begin
   @(negedge clk); rst_n=0; core_result_valid=0; arb_ready=0; start=0;
   repeat(2) @(posedge clk);
   @(negedge clk); rst_n=1; ptr=0; hold_lane=-1;
  end
 endtask
 initial begin
  reset_model(); check_edge();
  if(N==4) begin
   @(negedge clk); core_result_valid=4'b0100; idx=2; core_result_data[idx*48+:48]={32'd7,16'd9}; check_edge();
   @(negedge clk); core_result_valid=4'b0101; core_result_data[0+:48]={32'd2,16'd4}; check_edge();
   @(negedge clk); arb_ready=1; check_edge(); if(winner!=2) $fatal(1,"FAIL C03 expected ID7");
   @(negedge clk); core_result_valid=1; check_edge(); if(winner!=0) $fatal(1,"FAIL C03 expected ID2");
   @(negedge clk); core_result_valid=0; check_edge();
   $display("PASS suite=c case=C03 seed=N/A expected=2 observed=2 errors=0");
  end
  for(run=0;run<4;run=run+1) begin
   reset_model();
   case(run) 0: seed=0; 1:seed=7; 2:seed=42; default:seed=2026; endcase
   rng=seed==0?1:seed; got=0; stall=0; max_wait=0;
   for(i=0;i<N;i=i+1) begin count[i]=0; waits[i]=0; core_result_data[i*48+:48]=48'h10000+i; end
   core_result_valid={N{1'b1}};
   for(k=0;got<4096;k=k+1) begin
    if(k>50000) $fatal(1,"FAIL arb watchdog");
    rng=next_rng(rng);
    arb_ready=run==0 || ((k<10 || k>=42) && (rng[0] || stall>=7));
    if(run!=0 && k>=10 && k<42) arb_ready=0;
    check_edge();
    if(arb_ready) begin
     if(winner!=got%N) $fatal(1,"FAIL arb round robin");
     got=got+1; stall=0; count[winner]=count[winner]+1;
     for(i=0;i<N;i=i+1) begin
      if(i==winner) waits[i]=0; else waits[i]=waits[i]+1;
      if(waits[i]>max_wait) max_wait=waits[i];
      if(waits[i]>=N) $fatal(1,"FAIL arb fairness");
     end
    end else stall=stall+1;
    @(negedge clk); if(arb_ready) core_result_data[winner*48+:48]=core_result_data[winner*48+:48]+N;
   end
   for(i=0;i<N;i=i+1) if(count[i]!=4096/N) $fatal(1,"FAIL arb counts");
   for(i=0;i<N;i=i+1)
    $display("COVER C04 N=%0d seed=%0d lane=%0d count=%0d",N,seed,i,count[i]);
   $display("PASS suite=c case=C04_N%0d seed=%0d expected=4096 observed=%0d errors=0 max_wait=%0d",N,seed,got,max_wait);
   // The last loop iteration already ended on a falling edge.
   // Stop accepting now, not at the next falling edge: otherwise a
   // rising edge between them transfers an uncounted result.
   arb_ready=0;
   if(run<3) core_result_valid=0;
  end
  check_edge(); // still valid, no ready: establish lock before reset
  if(hold_lane<0 || arb_ready!==1'b0)
   $fatal(1,"FAIL arb reset precondition N=%0d",N);
  reset_model(); core_result_valid=1; core_result_data[0+:48]=48'hfedcba; arb_ready=1; check_edge();
  @(negedge clk); core_result_valid=0; start=1; @(posedge clk);
  @(negedge clk); start=0; ptr=0; hold_lane=-1; core_result_valid={N{1'b1}}; check_edge();
  if(winner!=0) $fatal(1,"FAIL start pointer");
  @(negedge clk); core_result_valid=0; arb_ready=0;
  check_edge(); // no phantom transfer after the final check
  $display("PASS suite=c case=C04_reset_N%0d seed=N/A expected=2 observed=2 errors=0",N);
  done=1;
 end
endmodule
module tb_result_arbiter;
 wire a,b,c;
 arb_case #(.N(1)) u1(a); arb_case #(.N(2)) u2(b); arb_case #(.N(4)) u4(c);
 initial begin wait(a&&b&&c); $finish; end
 initial begin #2000000; $fatal(1,"FAIL arb timeout"); end
endmodule
