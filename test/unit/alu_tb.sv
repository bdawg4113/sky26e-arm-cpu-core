`default_nettype none
`timescale 1ns / 1ps

// Plain-vector ports around alu (and dec_to_alu) for test_alu.py.
module alu_tb
  import cpu_pkg::*;
(
  input  logic  [4:0] op,       // alu_op_e
  input  logic [31:0] a,
  input  logic [31:0] b,
  input  logic  [3:0] nzcv_in,
  output logic [31:0] result,
  output logic  [3:0] nzcv_out,
  input  logic  [4:0] dec_op,   // dec_alu_e
  output logic  [4:0] mapped    // dec_to_alu(dec_op)
);
  apsr_t flags_out;
  alu dut (.alu_op_i(alu_op_e'(op)), .a_i(a), .b_i(b), .apsr_i(apsr_t'(nzcv_in)),
           .result_o(result), .apsr_o(flags_out));
  assign nzcv_out = flags_out;
  assign mapped   = dec_to_alu(dec_alu_e'(dec_op));
endmodule
