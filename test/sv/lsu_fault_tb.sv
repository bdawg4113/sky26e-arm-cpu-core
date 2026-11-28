`timescale 1ns/1ps
module lsu_fault_tb;
  logic clock=0, reset_n=0;
  always #5 clock=~clock;
  logic req_valid=0, req_ready, req_write=0, req_signed=0;
  logic [31:0] req_addr=0, req_wdata=0, rsp_rdata;
  logic [1:0] req_size=2;
  logic rsp_valid, rsp_ready=0, rsp_err, busy;
  logic data_req_valid, data_req_ready, data_req_write, data_rsp_valid, data_rsp_err;
  logic [31:0] data_req_addr, data_req_wdata, data_rsp_data;
  logic [1:0] data_req_size;
  logic multi_valid=0, multi_is_load=0, multi_is_push=0, multi_is_stack=0;
  logic [3:0] multi_base_reg=4;
  logic [31:0] multi_base_addr=32'h20000000;
  logic [15:0] multi_reg_list=16'h000f;
  logic multi_ready, multi_done, multi_base_writeback, multi_fault;
  logic [31:0] multi_new_base, multi_load_data;
  logic [3:0] multi_store_reg, multi_load_reg;
  wire [31:0] multi_store_data = 32'h12340000 + {28'b0,multi_store_reg};
  logic multi_load_valid, multi_load_ready=1;
  load_store_unit #(.ENABLE_MULTI(1)) dut(.bus_busy(), .*);

  logic if_req_valid=0, if_req_ready, if_rsp_valid, if_rsp_err;
  logic [31:0] if_req_addr=0, if_rsp_data;
  logic manager_busy, hwrite_o, hmastlock_o;
  logic [31:0] haddr_o, hwdata_o, hrdata_i;
  logic [1:0] htrans_o;
  logic [2:0] hsize_o, hburst_o;
  logic [3:0] hprot_o;
  logic hready_i, hresp_i;
  ahb_manager manager(.busy(manager_busy), .*);

  logic active=0, wr=0;
  logic [31:0] addr=0;
  logic [31:0] error_addr=32'hffffffff;
  integer waits=0, wait_setting=0, err_phase=0;
  integer issued=0, completions=0, writes=0, loads=0, fetch_errors=0;
  assign hresp_i = active && addr == error_addr && waits == 0;
  assign hready_i = waits == 0 && (!hresp_i || err_phase == 1);
  assign hrdata_i = 32'h89abcdef;
  always @(posedge clock) begin
    if (!reset_n) begin active<=0; waits<=0; err_phase<=0; end
    else begin
      if (data_req_valid && data_req_ready) issued++;
      if (data_rsp_valid) completions++;
      if (multi_load_valid && multi_load_ready) loads++;
      if (if_rsp_valid && if_rsp_err) fetch_errors++;
      if (waits > 0) waits<=waits-1;
      else if (hresp_i && !hready_i) err_phase<=1;
      if (hready_i) begin
        if (active && wr && !hresp_i) writes++;
        active<=htrans_o[1]; wr<=hwrite_o; addr<=haddr_o;
        err_phase<=0;
        if (htrans_o[1]) begin
          waits<=wait_setting;
          if (hsize_o == 2 && |haddr_o[1:0]) $fatal(1,"unaligned word reached AHB");
          if (hsize_o == 1 && haddr_o[0]) $fatal(1,"unaligned half reached AHB");
        end
      end
    end
  end
  task automatic access(input bit write_op, input logic [31:0] a,
                         input logic [1:0] size, input bit error_expected,
                         input bit bus_expected);
    integer before_issued;
    begin
      before_issued=issued;
      @(negedge clock); req_valid=1; req_write=write_op; req_addr=a; req_size=size;
      do @(posedge clock); while (!req_ready);
      @(negedge clock); req_valid=0; req_addr=0;
      wait(rsp_valid); @(negedge clock);
      repeat(3) begin
        if (!rsp_valid || rsp_err !== error_expected) $fatal(1,"fault response not held");
        if (error_expected && rsp_rdata !== 0) $fatal(1,"fault leaked read data");
        @(negedge clock);
      end
      if (issued-before_issued != int'(bus_expected)) $fatal(1,"unexpected bus issue");
      rsp_ready=1; @(negedge clock); rsp_ready=0;
    end
  endtask
  task automatic multi(input bit read_op, input logic [31:0] base, input bit expect_fault);
    begin
      @(negedge clock); multi_base_addr=base; multi_is_load=read_op; multi_valid=1;
      do @(posedge clock); while(!multi_ready);
      @(negedge clock); multi_valid=0;
      wait(multi_done); @(negedge clock);
      if (multi_fault !== expect_fault || (expect_fault && multi_base_writeback))
        $fatal(1,"multi fault/writeback mismatch");
      if (issued != completions) $fatal(1,"multi ended before draining accepted requests");
      @(negedge clock);
    end
  endtask
  initial begin
    repeat(2) @(negedge clock); reset_n=1;
    for (integer w=0; w<3; w++) begin
      wait_setting=w;
      for (integer wr_op=0; wr_op<2; wr_op++) begin
        for (integer lane=1; lane<4; lane++) access(1'(wr_op),32'h20000000+32'(lane),2,1,0);
        access(1'(wr_op),32'h20000001,1,1,0);
        access(1'(wr_op),32'h20000003,1,1,0);
        access(1'(wr_op),32'h20000001,0,0,1);
        error_addr=32'h20000000;
        access(1'(wr_op),32'h20000000,2,1,1);
        error_addr=32'hffffffff;
        access(1'(wr_op),32'h20000000,2,0,1);
      end
    end
    multi(0,32'h20000001,1);
    multi(1,32'h20000002,1);
    // First beat fails: remaining queued requests must be cancelled/drained,
    // with no load writeback, base writeback, or successful store side effects.
    for(integer rd=0; rd<2; rd++) begin
      integer old_writes, old_loads;
      old_writes=writes; old_loads=loads;
      error_addr=32'h20000000; multi(1'(rd),32'h20000000,1);
      if (writes!=old_writes || loads!=old_loads) $fatal(1,"faulting multi committed");
    end
    error_addr=32'h20000004;
    multi(1,32'h20000000,1); // later beat faults; older successful beats may complete
    error_addr=32'hffffffff;
    multi(1,32'h20000000,0);
    multi(0,32'h20000000,0);
    // All sixteen load replies can arrive while writeback is paused.
    // The bus cannot hold them for us; every register must still be delivered.
    begin
      integer old_completions, old_loads;
      old_completions=completions; old_loads=loads;
      multi_reg_list=16'hffff; multi_load_ready=0; wait_setting=0;
      fork
        multi(1,32'h20000000,0);
        begin
          wait(completions==old_completions+16);
          repeat(3) @(negedge clock);
          if(loads!=old_loads || multi_done) $fatal(1,"ignored writeback backpressure");
          multi_load_ready=1;
        end
      join
      if(loads!=old_loads+16) $fatal(1,"lost buffered load replies");
      // An ERROR must drain and finish even when writeback stays paused.
      multi_load_ready=0; error_addr=32'h20000008;
      multi(1,32'h20000000,1);
      multi_load_ready=1;
    end
    // Reset must discard a buffered fault response.
    @(negedge clock); req_valid=1; req_addr=1; req_size=2;
    do @(posedge clock); while(!req_ready);
    @(negedge clock); req_valid=0; reset_n=0;
    @(negedge clock);
    if(rsp_valid || busy) $fatal(1,"fault survived reset");
    $display("PASS: alignment, load/store ERROR with waits, held faults, multi abort/drain, recovery, reset");
    $finish;
  end
  initial begin #100000; $fatal(1,"timeout"); end
endmodule
