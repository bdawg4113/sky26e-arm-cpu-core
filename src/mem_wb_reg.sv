`timescale 1ns / 1ps
`default_nettype none

// MEM/WB: capture the entire instruction bundle on each rising edge.
// Synchronous active-low reset, matching the existing pipeline registers.
module mem_wb_reg
  import cpu_pkg::*;
(
  input  logic clock,
  input  logic reset_n,
  input  mem_wb_t mem_wb_i,
  input logic hold,
  output mem_wb_t mem_wb_o
);
  always_ff @(posedge clock) begin
    if (!reset_n)
      mem_wb_o <= '0;
    else if (hold == '1)
      mem_wb_o <= mem_wb_o;
    else
      mem_wb_o <= mem_wb_i;
  end
endmodule

`default_nettype wire
