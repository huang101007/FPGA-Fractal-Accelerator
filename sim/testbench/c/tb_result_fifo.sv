`timescale 1ns/1ps
module fifo_case #(parameter D=2)(output reg done=0);
 reg clk=0,rst_n=0,arb_valid=0,head_ready=0;
 reg [47:0] arb_data=0;
 wire arb_ready,head_valid,fifo_full; wire [47:0] head_data;
 result_fifo #(.FIFO_DEPTH(D)) dut(.*);
 always #5 clk=~clk;
 reg [47:0] model[$]; reg [47:0] tmp;
 integer pushes,pops,simul,full_hits,empty_hits,seq=0,i,k,s,seed,stall;
 reg [31:0] rng; reg push,pop;
 function automatic [31:0] next_rng(input [31:0] x);
  reg [31:0] y; begin y=x^(x<<13); y=y^(y>>17); next_rng=y^(y<<5); end
 endfunction
 task automatic step(input bit v,r);
  begin
   @(negedge clk); arb_valid=v; head_ready=r; arb_data=48'h100000000+seq;
   @(posedge clk);
   if(arb_ready !== (model.size()<D) || head_valid !== (model.size()>0) || fifo_full !== (model.size()==D)) $fatal(1,"FAIL FIFO D=%0d flags q=%0d",D,model.size());
   if(model.size()>0 && head_data!==model[0]) $fatal(1,"FAIL FIFO head D=%0d expected=%h actual=%h",D,model[0],head_data);
   push=v && arb_ready; pop=r && head_valid;
   if(model.size()==D && v && r) full_hits=full_hits+1;
   if(model.size()==0 && v && r) empty_hits=empty_hits+1;
   if(pop) begin tmp=model.pop_front(); pops=pops+1; end
   if(push) begin model.push_back(arb_data); pushes=pushes+1; seq=seq+1; end
   if(push&&pop) simul=simul+1;
   #1;
   if(dut.count!==model.size() || pushes-pops!=model.size()) $fatal(1,"FAIL FIFO occupancy D=%0d",D);
   if(arb_ready !== (model.size()<D) || head_valid !== (model.size()>0) || fifo_full !== (model.size()==D)) $fatal(1,"FAIL FIFO post flags");
  end
 endtask
 task automatic reset_epoch;
  begin
   @(negedge clk); rst_n=0; arb_valid=0; head_ready=0; model.delete(); pushes=0; pops=0; seq=seq+100000;
   repeat(2) @(posedge clk); #1;
   if(arb_ready!==0 || head_valid!==0 || fifo_full!==0 || dut.count!==0) $fatal(1,"FAIL FIFO reset");
   @(negedge clk); rst_n=1;
  end
 endtask
 initial begin
  reset_epoch(); simul=0; full_hits=0; empty_hits=0;
  step(1,1); for(i=1;i<D;i=i+1) step(1,0);
  step(1,1); step(1,1); // same offered item until accepted
  for(i=0;i<D;i=i+1) step(0,1);
  if(D==2 && pops!=3) $fatal(1,"FAIL C05 expected 3 pops");
  if(D==2) $display("PASS suite=c case=C05 seed=N/A expected=3 observed=%0d errors=0",pops);
  reset_epoch(); for(i=0;i<D;i=i+1) step(1,0); reset_epoch();
  step(1,0); reset_epoch(); reset_epoch();
  for(s=0;s<3;s=s+1) begin
   case(s) 0:seed=7;1:seed=42;default:seed=2026;endcase
   reset_epoch(); rng=seed; stall=0; simul=0; full_hits=0; empty_hits=0;
   step(1,1); for(i=1;i<D;i=i+1) step(1,0); step(1,1); step(1,1);
   for(i=0;i<4*D+100;i=i+1) step(1,1);
   for(k=0;k<4096;k=k+1) begin
    rng=next_rng(rng);
    // If a previous valid was blocked, keep presenting the same item.
    step((arb_valid&&!push)||rng[1], (rng[0]||stall>=7) && !(k>=20&&k<52));
    if(head_ready) stall=0; else stall=stall+1;
   end
   if(arb_valid&&!push) step(1,1); // last pending offer; if full, retry
   if(arb_valid&&!push) step(1,1);
   while(model.size()>0) step(0,1);
   step(0,1);
   if(pushes!=pops || pushes<2*D || simul==0 || full_hits==0 || empty_hits==0) $fatal(1,"FAIL FIFO coverage");
   $display("PASS suite=c case=C06_D%0d seed=%0d expected=%0d observed=%0d errors=0 simultaneous=%0d full_rw=%0d empty_rw=%0d",D,seed,pushes,pops,simul,full_hits,empty_hits);
  end
  done=1;
 end
endmodule
module tb_result_fifo;
 wire a,b; fifo_case #(.D(2)) u2(a); fifo_case #(.D(64)) u64(b);
 initial begin wait(a&&b); $finish; end
 initial begin #2000000; $fatal(1,"FAIL FIFO timeout"); end
endmodule
