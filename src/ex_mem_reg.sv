`timescale 1ns / 1ps
`default_nettype none

// Synchronous active-low reset, matching mem_wb_reg.
module ex_mem_reg
  import cpu_pkg::*;
(
  input  logic clock,
  input  logic reset_n,
  input  ex_mem_t ex_mem_i,
  input logic hold,
  output ex_mem_t ex_mem_o,
  output logic data_access
);
  always_ff @(posedge clock) begin
    if (!reset_n)
      ex_mem_o <= '0;
    else if (hold == '1)
      ex_mem_o <= ex_mem_o;
    else
      ex_mem_o <= ex_mem_i;
  end
// Decode the registered MEM-stage request, not the current EX input.
  assign data_access = (ex_mem_o.mem_ctl[4:3] == MemRead)
                    || (ex_mem_o.mem_ctl[4:3] == MemWrite);
endmodule

`default_nettype wire

