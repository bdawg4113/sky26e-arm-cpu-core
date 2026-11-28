`timescale 1ns / 1ps
module lsu_ahb_tb;
  logic clock=0, reset_n=0;
  always #5 clock=~clock;
  logic req_valid=0, req_ready, req_write=0, req_signed=0;
  logic [31:0] req_addr=0, req_wdata=0, rsp_rdata;
  logic [1:0] req_size=0;
  logic rsp_valid, rsp_ready=0, lsu_busy;
  logic data_req_valid, data_req_ready, data_req_write;
  logic [31:0] data_req_addr, data_req_wdata, data_rsp_data;
  logic [1:0] data_req_size;
  logic data_rsp_valid, data_rsp_err, if_rsp_err, rsp_err;
  logic hresp_i = 0;
  logic if_req_valid=0, if_req_ready, if_rsp_valid;
  logic [31:0] if_req_addr=0, if_rsp_data;
  logic busy, hwrite_o, hmastlock_o;
  logic [31:0] haddr_o, hwdata_o, hrdata_i;
  logic [1:0] htrans_o;
  logic [2:0] hsize_o, hburst_o;
  logic [3:0] hprot_o;
  logic hready_i;
  load_store_unit lsu( .busy(lsu_busy), .bus_busy(),
    .multi_valid(1'b0), .multi_is_load(1'b0), .multi_is_push(1'b0), .multi_is_stack(1'b0),
    .multi_base_reg(4'b0), .multi_base_addr(32'b0), .multi_reg_list(16'b0),
    .multi_store_data(32'b0), .multi_load_ready(1'b1),
    .multi_ready(), .multi_done(), .multi_fault(), .multi_base_writeback(),
    .multi_new_base(), .multi_store_reg(), .multi_load_reg(),
    .multi_load_valid(), .multi_load_data(), .* );
  ahb_manager manager(.*);

  logic [31:0] memory [0:15];
  logic mem_active=0, mem_write=0;
  logic [31:0] mem_addr=0;
  logic [2:0] mem_size=0;
  integer waits=0, wait_setting=0, writes=0, fetches=0, responses=0;
  assign hready_i = (waits == 0);
  assign hrdata_i = memory[mem_addr[5:2]];
  logic held=0;
  logic [75:0] held_bus;
  wire [75:0] current_bus = {haddr_o,htrans_o,hwrite_o,hsize_o,hprot_o,
                             hburst_o,hmastlock_o,hwdata_o};
  always @(posedge clock) begin
    if (!reset_n) begin
      mem_active <= 0; waits <= 0; held <= 0;
    end else begin
      if (held && current_bus !== held_bus) $fatal(1,"bus changed during wait");
      held <= !hready_i;
      held_bus <= current_bus;
      if (if_rsp_valid) begin
        if (if_rsp_data !== 32'h87654321) $fatal(1,"fetch routed incorrectly");
        fetches = fetches+1;
      end
      if (data_rsp_valid) responses = responses+1;
      if (waits != 0) waits <= waits-1;
      else begin
        if (mem_active && mem_write) begin
          for (integer lane=0; lane<4; lane=lane+1)
            if (lane >= int'(mem_addr[1:0]) && lane < int'(mem_addr[1:0])+(1<<mem_size))
              memory[mem_addr[5:2]][lane*8 +: 8] <= hwdata_o[lane*8 +: 8];
          writes = writes+1;
        end
        mem_active <= htrans_o[1];
        mem_write <= hwrite_o; mem_addr <= haddr_o; mem_size <= hsize_o;
        if (htrans_o[1]) begin
          waits <= wait_setting;
          if (hburst_o !== 0 || hmastlock_o !== 0) $fatal(1,"bad attributes");
          if (hprot_o !== ((haddr_o < 32'h20000000) ? 4'b0010 : 4'b0011))
            $fatal(1,"bad hprot");
        end
      end
    end
  end
  task automatic access(input bit wr, input logic [31:0] addr,
                        input logic [1:0] size, input bit signext,
                        input logic [31:0] value, expected);
    integer old_responses;
    begin
      old_responses=responses;
      @(negedge clock);
      req_valid=1; req_write=wr; req_addr=addr; req_size=size;
      req_signed=signext; req_wdata=value;
      do @(posedge clock); while (!req_ready);
      @(negedge clock);
      req_valid=0;
      // Deliberately change inputs: response must use saved metadata.
      req_addr=32'hdeadbeef; req_size=2'b11; req_signed=0; req_write=~wr;
      wait(rsp_valid);
      @(negedge clock);
      if (rsp_err || rsp_rdata !== expected) $fatal(1,"load %h size %d got %h expected %h",addr,size,rsp_rdata,expected);
      repeat (3) begin
        @(negedge clock);
        if (!rsp_valid || rsp_rdata !== expected || req_ready)
          $fatal(1,"response not held under backpressure");
      end
      if (responses != old_responses+1) $fatal(1,"duplicate/missing completion");
      rsp_ready=1;
      @(negedge clock); rsp_ready=0;
    end
  endtask
  initial begin
    for (integer i=0;i<16;i=i+1) memory[i]=0;
    memory[0]=32'h87654321;
    repeat(2) @(negedge clock);
    reset_n=1;
    // Fetch and data contend; data wins, fetch follows and overlaps data phase.
    fork
      begin
        @(negedge clock); if_req_valid=1; if_req_addr=0;
        do @(posedge clock); while (!if_req_ready);
        @(negedge clock); if_req_valid=0;
      end
      access(1,32'h20000004,2,0,32'h11223344,0);
    join
    access(0,32'h20000004,2,0,0,32'h11223344);
    for(integer w=0;w<3;w=w+1) begin
      wait_setting=w*2; // zero, two and four wait cycles
      for(integer lane=0;lane<4;lane=lane+1) begin
        access(1,32'h20000008+32'(lane),0,0,32'h80+32'(lane),0);
        access(0,32'h20000008+32'(lane),0,0,0,32'h80+32'(lane));
        access(0,32'h20000008+32'(lane),0,1,0,32'hffffff80+32'(lane));
      end
      for(integer half=0;half<2;half=half+1) begin
        access(1,32'h2000000c+32'(half*2),1,0,32'hfedc,0);
        access(0,32'h2000000c+32'(half*2),1,0,0,32'hfedc);
        access(0,32'h2000000c+32'(half*2),1,1,0,32'hfffffedc);
      end
    end
    if (writes != 19 || fetches != 1) $fatal(1,"wrong transaction count");
    // Reset cancels local queued/pending work and drops held completion.
    @(negedge clock); reset_n=0;
    repeat(2) @(negedge clock);
    if (rsp_valid || busy || lsu_busy || htrans_o != 0) $fatal(1,"reset state");
    reset_n=1; wait_setting=0;
    access(0,32'h20000004,2,0,0,32'h11223344);
    $display("PASS: 57 data operations; byte/half/word lanes, signed loads, waits, response holding, fetch routing, reset");
    $finish;
  end
  initial begin #100000; $fatal(1,"timeout"); end
endmodule
