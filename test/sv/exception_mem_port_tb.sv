`timescale 1ns/1ps
module exception_mem_port_tb;
  logic clock=0, reset_n=0;
  always #5 clock=~clock;
  logic normal_busy=0, normal_req_valid=0, normal_req_ready, normal_req_write=0;
  logic [31:0] normal_req_addr=32'h20000000, normal_req_wdata=0;
  logic [1:0] normal_req_size=2;
  logic normal_rsp_valid, normal_rsp_err;
  logic [31:0] normal_rsp_data;
  logic exc_active=0, exc_req_valid=0, exc_grant, exc_req_ready, exc_req_write=0;
  logic [31:0] exc_req_addr=0, exc_req_wdata=0;
  logic exc_rsp_valid, exc_rsp_err;
  logic [31:0] exc_rsp_data;
  logic data_req_valid, data_req_ready, data_req_write, data_rsp_valid, data_rsp_err;
  logic [31:0] data_req_addr, data_req_wdata, data_rsp_data;
  logic [1:0] data_req_size;
  exception_mem_port dut(.*);
  logic if_req_valid=0, if_req_ready, if_rsp_valid, if_rsp_err;
  logic [31:0] if_req_addr=0, if_rsp_data;
  logic busy, hwrite_o, hmastlock_o;
  logic [31:0] haddr_o, hwdata_o, hrdata_i;
  logic [1:0] htrans_o;
  logic [2:0] hsize_o, hburst_o;
  logic [3:0] hprot_o;
  logic hready_i, hresp_i;
  ahb_manager manager(.*);
  logic active=0, wr=0;
  logic [31:0] addr=0, error_addr=32'hffffffff;
  integer waits=0, wait_setting=0, err_phase=0;
  integer normal_responses=0, exc_responses=0, exc_errors=0, writes=0;
  integer accepted=0, consecutive=0, max_consecutive=0;
  logic [31:0] expected_addr[0:31];
  integer head=0, tail=0;
  assign hresp_i = active && addr == error_addr && waits == 0;
  assign hready_i = waits==0 && (!hresp_i || err_phase==1);
  assign hrdata_i = addr ^ 32'h55aa55aa;
  always @(posedge clock) begin
    if(!reset_n) begin active<=0; waits<=0; err_phase<=0; end
    else begin
      if(exc_req_valid && exc_req_ready) begin
        expected_addr[tail]=exc_req_addr; tail++;
        accepted++; consecutive++;
        if(consecutive>max_consecutive) max_consecutive=consecutive;
      end else consecutive=0;
      if(normal_rsp_valid) begin
        normal_responses++;
        if(exc_rsp_valid) $fatal(1,"response routed to both clients");
      end
      if(exc_rsp_valid) begin
        if(head==tail) $fatal(1,"unsolicited response");
        if(!exc_rsp_err && exc_rsp_data !== (expected_addr[head]^32'h55aa55aa))
          $fatal(1,"out of order response");
        head++;
        exc_responses++;
        if(exc_rsp_err) exc_errors++;
      end
      if(waits>0) waits<=waits-1;
      else if(hresp_i && !hready_i) err_phase<=1;
      if(hready_i) begin
        if(active && wr && !hresp_i) writes++;
        active<=htrans_o[1]; wr<=hwrite_o; addr<=haddr_o; err_phase<=0;
        if(htrans_o[1]) waits<=wait_setting;
      end
    end
  end
  task automatic send_exc(input logic [31:0] a, input bit w);
    begin
      @(negedge clock); exc_req_valid=1; exc_req_addr=a; exc_req_write=w;
      do @(posedge clock); while(!exc_req_ready);
    end
  endtask
  task automatic release_port;
    begin
      @(negedge clock); exc_req_valid=0;
      wait(head==tail);
      @(negedge clock); exc_active=0;
      repeat(2) @(negedge clock);
      if(exc_grant) $fatal(1,"ownership not released");
    end
  endtask
  initial begin
    repeat(2) @(negedge clock); reset_n=1;
    // The port isn't granted while the LSU is busy (a multi-transfer, or an
    // older access still in MEM); those requests still get through.
    @(negedge clock); normal_req_valid=1; normal_busy=1; wait_setting=3;
    do @(posedge clock); while(!normal_req_ready);
    @(negedge clock); normal_req_valid=0; exc_active=1;
    wait(normal_rsp_valid);
    repeat(3) begin
      @(negedge clock);
      if(exc_grant) $fatal(1,"takeover while the LSU is busy");
    end
    normal_busy=0; wait_setting=0;
    @(negedge clock);
    if(!exc_grant || normal_req_ready) $fatal(1,"port not taken over once the LSU is free");
    // Equivalent to a vector read followed by an eight-word frame.
    send_exc(32'h2c,0);
    for(integer i=0;i<8;i++) send_exc(32'h20000100+32'(i*4),1);
    release_port();
    if(normal_responses!=1 || exc_responses!=9 || writes!=8 || max_consecutive<9)
      $fatal(1,"wrong routing/count/throughput");
    // Eight unstack reads with wait states.
    exc_active=1; wait_setting=2;
    for(integer i=0;i<8;i++) send_exc(32'h20000100+32'(i*4),0);
    release_port();
    if(exc_responses!=17) $fatal(1,"lost unstack response");
    // A local alignment error must not become an AHB transfer.
    exc_active=1;
    send_exc(32'h20000101,1);
    release_port();
    if(exc_errors!=1 || writes!=8) $fatal(1,"alignment error missing");
    // ERROR cancels the following accepted write and reports both errors.
    exc_active=1; wait_setting=0; error_addr=32'h20000200;
    send_exc(32'h20000200,1);
    send_exc(32'h20000204,1);
    @(negedge clock); exc_req_valid=0;
    release_port();
    if(exc_errors!=3 || writes!=8) $fatal(1,"ERROR did not cancel following write");
    // Normal traffic resumes without stale exception responses.
    error_addr=32'hffffffff;
    @(negedge clock); normal_req_valid=1;
    do @(posedge clock); while(!normal_req_ready);
    @(negedge clock); normal_req_valid=0;
    wait(normal_rsp_valid); @(posedge clock); @(negedge clock);
    if(normal_responses!=2) $fatal(1,"normal traffic did not resume");
    $display("PASS: normal drain, 9 consecutive requests, waits, ordered replies, alignment, ERROR cancellation, release");
    $finish;
  end
  initial begin #100000; $fatal(1,"timeout"); end
endmodule
