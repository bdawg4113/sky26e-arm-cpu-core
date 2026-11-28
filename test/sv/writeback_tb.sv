`timescale 1ns/1ps
module writeback_tb;
logic clock=0; always #5 clock=~clock;
logic reset_n=0,enable_i=1;
wire multi_start_i,start_ready_o,busy_o;
logic [3:0] multi_base_reg_i=13;
wire multi_load_valid,multi_load_ready,multi_done,multi_base_writeback;
wire [3:0] multi_load_reg;
wire [31:0] multi_load_data,multi_new_base;
wire rf_we_o,redirect_valid_o,instr_done_o;
wire [3:0] rf_rd_o;
wire [31:0] rf_data_o,redirect_pc_o; wire redirect_thumb_o;
writeback dut(.*);
logic command_valid=0,is_load=0,is_push=0,is_stack=0;
logic [31:0] base_addr=0;
logic [15:0] reg_list=0;
wire multi_valid=command_valid && start_ready_o;
wire multi_ready;
assign multi_start_i=multi_valid && multi_ready;
wire [3:0] store_reg;
logic [31:0] regs[0:15],memory[0:255];
wire [31:0] store_data=regs[store_reg];
wire data_req_valid,data_req_write,lsu_busy;
logic data_req_ready=0,data_rsp_valid=0;
wire [31:0] data_req_addr,data_req_wdata;
wire [1:0] data_req_size;
logic [31:0] data_rsp_data=0;
wire normal_ready,normal_valid;
logic normal_req_valid=0, normal_write=0, normal_rsp_ready=1;
logic [31:0] normal_addr=0, normal_wdata=0;
integer normal_requests=0, normal_responses=0, total_ops=0;
logic [31:0] expected_memory[0:255];
logic [31:0] expected_addr[0:15], expected_store[0:15];
integer requests=0, expected_requests=0;
bit expected_load=0;
wire [31:0] normal_data;
load_store_unit #(.ENABLE_MULTI(1'b1)) lsu (
.clock(clock),.reset_n(reset_n),.req_valid(normal_req_valid),.req_ready(normal_ready),
.req_write(normal_write),.req_addr(normal_addr),.req_wdata(normal_wdata),.req_size(2'b10),.req_signed(1'b0),
.rsp_valid(normal_valid),.rsp_ready(normal_rsp_ready),.rsp_rdata(normal_data),.busy(lsu_busy),
.data_req_valid(data_req_valid),.data_req_ready(data_req_ready),
.data_req_write(data_req_write),.data_req_addr(data_req_addr),
.data_req_wdata(data_req_wdata),.data_req_size(data_req_size),
.data_rsp_valid(data_rsp_valid),.data_rsp_data(data_rsp_data),.data_rsp_err(1'b0),
.rsp_err(),.multi_fault(),
.multi_valid(multi_valid),.multi_ready(multi_ready),
.multi_is_load(is_load),.multi_is_push(is_push),.multi_is_stack(is_stack),
.multi_base_reg(multi_base_reg_i),.multi_base_addr(base_addr),.multi_reg_list(reg_list),
.multi_done(multi_done),.multi_base_writeback(multi_base_writeback),.multi_new_base(multi_new_base),
.multi_store_reg(store_reg),.multi_store_data(store_data),
.multi_load_valid(multi_load_valid),.multi_load_ready(multi_load_ready),
.multi_load_reg(multi_load_reg),.multi_load_data(multi_load_data));

integer cycles=0, delay_count=0,index_q=0;
bit bus_pending=0,write_q=0,stall_finish=0;
logic [31:0] store_q;
integer finish_stall_count=0;
// Variable request/response waits and occasional WB pauses.
always @(negedge clock) begin
 cycles=cycles+1;
 data_req_ready=reset_n && !bus_pending && (cycles%3!=0);
 if(stall_finish && multi_done) finish_stall_count=4;
 if(finish_stall_count>0) begin enable_i=0;finish_stall_count=finish_stall_count-1;end
 else enable_i=(cycles%5!=0);
end
always @(posedge clock) begin
 data_rsp_valid<=0;
 if(!reset_n) begin bus_pending=0;delay_count=0;end
 else begin
  if(bus_pending) begin
   if(delay_count==0) begin
    if(write_q) memory[index_q]=store_q;
    data_rsp_data<=memory[index_q];data_rsp_valid<=1;bus_pending=0;
   end else delay_count=delay_count-1;
  end
  if(data_req_valid && data_req_ready) begin
   if(bus_pending) $fatal(1,"multiple outstanding requests");
   index_q=int'((data_req_addr-32'h20000000)>>2);
   if(index_q<0 || index_q>255) $fatal(1,"bad address");
   write_q=data_req_write;store_q=data_req_wdata;
   delay_count=cycles%4;bus_pending=1;
  end
 end
end
integer writes=0,redirects=0,completions=0;
integer expected_writes=0,expected_redirects=0;
logic [31:0] expected_data[0:16],expected_pc;
logic [3:0] expected_reg[0:16];
bit check_results=0;
always @(posedge clock) begin
 if(reset_n) begin
  if(normal_req_valid && normal_ready) normal_requests++;
  if(normal_valid && normal_rsp_ready) normal_responses++;
  if(check_results && normal_valid) $fatal(1,"multi response leaked to ordinary path");
  if(check_results && data_req_valid && data_req_ready) begin
   if(requests>=expected_requests) $fatal(1,"extra memory request");
   if(data_req_addr!==expected_addr[requests] || data_req_write!==!expected_load || data_req_size!==2'b10)
    $fatal(1,"memory request address/order/type mismatch #%0d",requests);
   if(!expected_load && data_req_wdata!==expected_store[requests])
    $fatal(1,"store data mismatch #%0d expected=%h actual=%h",requests,expected_store[requests],data_req_wdata);
   requests++;
  end
  if(rf_we_o) begin
   if(!enable_i || !busy_o) $fatal(1,"unexpected commit");
   if(check_results && (writes>=expected_writes || rf_rd_o!==expected_reg[writes] || rf_data_o!==expected_data[writes]))
     $fatal(1,"write mismatch #%0d r%0d=%h",writes,rf_rd_o,rf_data_o);
   regs[rf_rd_o]=rf_data_o;writes=writes+1;
  end
  if(redirect_valid_o) begin
   if(!instr_done_o || redirect_pc_o!==expected_pc) $fatal(1,"early/bad redirect");
   redirects=redirects+1;
  end
  if(instr_done_o) begin
   if(check_results && (writes!=expected_writes || requests!=expected_requests)) $fatal(1,"early completion");
   completions=completions+1;
  end
 end
end
task tick; begin @(posedge clock);#1;@(negedge clock);#1;end endtask
task run_op(input bit load_op,push_op,stack_op,input logic [15:0] mask,
            input logic [3:0] base,input logic [31:0] old_base,input bit pause_finish);
 integer n,k,idx,timeout_count;
 logic [31:0] start_addr,final_base;
 begin
  n=$countones(mask);start_addr=push_op ? old_base-32'(4*n):old_base;
  final_base=push_op ? start_addr:old_base+32'(4*n);
  expected_writes=0;expected_redirects=0;k=0;
  requests=0;expected_requests=n;expected_load=load_op;
  // Snapshot before the DUT runs; never derive store expectations from
  // memory AFTER a DUT store has already changed it.
  for(integer m=0;m<256;m++) expected_memory[m]=memory[m];
  for(integer r=0;r<16;r=r+1) if(mask[r]) begin
   idx=int'((start_addr-32'h20000000)>>2)+k;
   expected_addr[k]=start_addr+32'(4*k);
   expected_store[k]=regs[r];
   if(!load_op) expected_memory[idx]=regs[r];
   if(load_op) begin
    if(r==15) begin expected_pc=memory[idx]&32'hfffffffe;expected_redirects=1;end
    else begin expected_reg[expected_writes]=4'(r);expected_data[expected_writes]=memory[idx];expected_writes++;end
   end
   k++;
  end
  if(stack_op || !load_op || !mask[base]) begin
   expected_reg[expected_writes]=base;expected_data[expected_writes]=final_base;expected_writes++;
  end
  writes=0;redirects=0;completions=0;check_results=1;stall_finish=pause_finish;
  is_load=load_op;is_push=push_op;is_stack=stack_op;reg_list=mask;
  multi_base_reg_i=base;base_addr=old_base;command_valid=1;
  #1;if(!multi_start_i) $fatal(1,"start not accepted");
  tick();command_valid=0;
  // Base register target must be retained after command acceptance.
  multi_base_reg_i=4'd12;
  timeout_count=0;
  while(completions==0) begin tick();timeout_count++;
   if(timeout_count>1000) $fatal(1,"timeout");
  end
  tick();tick();
  if(requests!=expected_requests || writes!=expected_writes || redirects!=expected_redirects || completions!=1 || busy_o)
   $fatal(1,"final result counts");
  for(integer m=0;m<256;m++)
   if(memory[m]!==expected_memory[m]) $fatal(1,"memory/guard mismatch word %0d",m);
  total_ops++;
  if(regs[15]!==32'hdeadbeef) $fatal(1,"PC incorrectly written to RF");
  check_results=0;stall_finish=0;
 end
endtask
// Ordinary transfers exercise the new LSU's single-access path before
// and after multi transfers, including response backpressure.
task normal_transfer(input bit wr,input logic [31:0] addr,wd);
 integer old_req,old_rsp,timeout_count,idx;
 logic [31:0] want;
 begin
  if(busy_o || lsu_busy) $fatal(1,"ordinary test started while busy");
  old_req=normal_requests;old_rsp=normal_responses;
  idx=int'((addr-32'h20000000)>>2);
  want=wr ? 32'b0 : memory[idx];
  normal_write=wr;normal_addr=addr;normal_wdata=wd;
  normal_rsp_ready=0;normal_req_valid=1;
  timeout_count=0;
  while(normal_requests==old_req) begin tick();timeout_count++;
   if(timeout_count>100) $fatal(1,"ordinary request timeout");end
  normal_req_valid=0;timeout_count=0;
  while(!normal_valid) begin tick();timeout_count++;
   if(timeout_count>100) $fatal(1,"ordinary response timeout");end
  repeat(3) begin
   if(!normal_valid || normal_data!==want || multi_load_valid || rf_we_o || instr_done_o)
    $fatal(1,"ordinary response held incorrectly or leaked into WB");
   tick();
  end
  normal_rsp_ready=1;tick();tick();
  if(normal_requests!=old_req+1 || normal_responses!=old_rsp+1 || lsu_busy)
   $fatal(1,"ordinary handshake counts");
  if(wr && memory[idx]!==wd) $fatal(1,"ordinary store result");
 end
endtask
initial begin
 for(integer i=0;i<256;i++) memory[i]=32'h1001+32'(4*i);
 for(integer i=0;i<16;i++) regs[i]=32'habc00000+32'(i);
 regs[15]=32'hdeadbeef;
 tick();reset_n=1;tick();
 normal_transfer(1,32'h20000300,32'h12345679);
 normal_transfer(0,32'h20000300,0);
 run_op(0,1,1,16'h40ff,13,32'h20000400,0); // PUSH LR + r0..7
 run_op(1,0,1,16'h80ff,13,32'h200003dc,0); // POP PC
 run_op(1,0,1,16'h8000,13,32'h20000200,1); // FINISH held after PC
 run_op(1,0,0,16'h0015,2,32'h20000100,1); // LDM base in list
 run_op(1,0,0,16'h0015,6,32'h20000100,1); // LDM base update
 run_op(0,0,0,16'h0025,0,32'h20000100,1); // STM
 run_op(1,0,1,16'h0001,13,32'h20000200,1); // POP no PC
 normal_transfer(1,32'h20000304,32'h98765431);
 normal_transfer(0,32'h20000304,0);
 // Every nonempty low-register mask for PUSH and STM. R0 is the
 // lowest listed STM base when present; when absent it still writes back.
 for(integer mask=1;mask<256;mask++) begin
  run_op(0,1,1,16'(mask),13,32'h20000400,(mask%2)==0);
  run_op(0,0,0,16'(mask),0,32'h20000100,(mask%2)!=0);
 end
 // Every low-register list, with pauses at final completion.
 for(integer mask=1;mask<256;mask++)
  run_op(1,0,1,16'(mask),13,32'h20000000,(mask%2)==0);
 // Reset after PC accepted and FINISH is buffered: no stale SP/redirect.
 check_results=0;stall_finish=1;is_load=1;is_push=0;is_stack=1;
 reg_list=16'h8000;multi_base_reg_i=13;base_addr=32'h20000200;command_valid=1;
 tick();command_valid=0;
 while(!multi_done) tick();
 tick(); // capture FINISH while enable is low
 if(!busy_o) $fatal(1,"completion was not retained");
 reset_n=0;tick();reset_n=1;stall_finish=0;finish_stall_count=0;tick();
 if(busy_o || rf_we_o || redirect_valid_o) $fatal(1,"reset did not cancel");
 run_op(1,0,1,16'h0002,13,32'h20000200,0);
 normal_transfer(0,32'h20000304,0);
 $display("PASS: %0d multi operations and %0d ordinary transfers; independent store request/memory scoreboard, guard words, 255 PUSH/STM/POP masks, WB pauses, FINISH buffering, PC/SP, reset",total_ops,normal_requests);
 $finish;
end
initial begin #2000000;$fatal(1,"global timeout");end
endmodule
