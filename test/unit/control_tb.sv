`default_nettype none
`timescale 1ns / 1ps

// Drives the decode_t fields control uses, for test_control.py.
module control_tb
  import cpu_pkg::*;
(
  input  logic        reg_we_i, b_imm, mem_read, mem_write, load_signed_i, link,
  input  logic  [2:0] bytes,
  input  logic  [3:0] rd, flags_mask,
  input  logic  [1:0] mem_size,
  input  logic  [4:0] alu,          // dec_alu_e
  output logic        reg_we, b_sel, load_signed,
  output logic  [3:0] set_flags,
  output logic  [4:0] alu_op,
  output logic  [1:0] mem_we_size, size, wb_sel
);
  decode_t   d;
  dec_alu_e  alu_out;

  always_comb begin
    d             = '0;
    d.reg_we      = reg_we_i;
    d.b_imm       = b_imm;
    d.mem_read    = mem_read;
    d.mem_write   = mem_write;
    d.load_signed = load_signed_i;
    d.link        = link;
    d.bytes       = bytes;
    d.rd          = rd;
    d.flags_mask  = flags_mask;
    d.mem_size    = mem_size;
    d.alu         = dec_alu_e'(alu);
  end

  control dut (.ctrl(d), .reg_we(reg_we), .b_sel(b_sel), .set_flags(set_flags),
               .alu_op_i(alu_out), .mem_we_size(mem_we_size), .size(size),
               .load_signed(load_signed), .wb_sel(wb_sel));
  assign alu_op = alu_out;
endmodule
