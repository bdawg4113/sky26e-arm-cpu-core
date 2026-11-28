`timescale 1ns/1ps
`default_nettype none

// Non-branch datapath controls. Branch resolution lives in branch_unit.sv.
module control (
  input  cpu_pkg::decode_t ctrl,        // from decoder

  output logic                 reg_we,       // to Register File
  output logic                 b_sel,        // to B MUX
  output logic           [3:0] set_flags,    // to APSR
  output cpu_pkg::dec_alu_e alu_op_i,    // to ALU
  output logic           [1:0] mem_we_size,  // to Load Store Unit
  output logic           [1:0] size,         // to Load Store Unit
  output logic                 load_signed,  // to Load Store Unit
  output logic           [1:0] wb_sel        // to WB MUX
);
  import cpu_pkg::*;

  assign reg_we      = ctrl.reg_we && (ctrl.rd != 4'hf);
  assign b_sel       = ctrl.b_imm;
  assign set_flags   = ctrl.flags_mask;
  assign size        = ctrl.mem_size;
  assign load_signed = ctrl.load_signed;

  always_comb begin
    mem_we_size = 2'b00;
    if (ctrl.mem_read)       mem_we_size = 2'b01;
    else if (ctrl.mem_write) mem_we_size = 2'b10;
  end

  always_comb begin
    wb_sel = 2'b00;
    if (ctrl.link)           wb_sel = (ctrl.bytes == 3'd4) ? 2'b10 : 2'b11;
    else if (ctrl.mem_read)  wb_sel = 2'b01;
  end

  assign alu_op_i = ctrl.alu;
endmodule

`default_nettype wire
