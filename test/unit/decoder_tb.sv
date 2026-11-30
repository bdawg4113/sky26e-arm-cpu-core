`default_nettype none
`timescale 1ns / 1ps

// The decoder's output struct as separate signals, for test_decoder.py.
module decoder_tb
  import cpu_pkg::*;
(
  input logic [31:0] instr
);
  decode_t d;
  decoder dut (.instr(instr), .dec(d));

  wire        valid = d.valid, illegal = d.illegal, halt = d.halt, fault = d.fault;
  wire  [2:0] bytes = d.bytes;
  wire  [4:0] alu = d.alu;
  wire  [3:0] ra = d.ra, rb = d.rb, rd = d.rd, rt = d.rt;
  wire        use_ra = d.use_ra, use_rb = d.use_rb, reg_we = d.reg_we, b_imm = d.b_imm;
  wire        pc_align = d.pc_align;
  wire [31:0] imm = d.imm;
  wire  [3:0] flags_mask = d.flags_mask;
  wire        mem_read = d.mem_read, mem_write = d.mem_write, load_signed = d.load_signed;
  wire  [1:0] mem_size = d.mem_size;
  wire  [1:0] branch = d.branch;
  wire  [3:0] cond = d.cond;
  wire        link = d.link;
  wire        multi = d.multi, multi_is_load = d.multi_is_load;
  wire        multi_is_push = d.multi_is_push, multi_is_stack = d.multi_is_stack;
  wire  [3:0] multi_base_reg = d.multi_base_reg;
  wire [15:0] multi_reg_list = d.multi_reg_list;
  wire        st2 = d.st2;
  wire  [3:0] sys_op = d.sys_op;
  wire  [7:0] sysm = d.sysm;
endmodule
