`timescale 1ns / 1ps
`default_nettype none

module special_regs
  import cpu_pkg::*;
(
  input  logic        clock,
  input  logic        reset_n,

  input  logic        exec_i,
  input  dec_sys_e    sys_op_i,
  input  logic  [7:0] sysm_i,
  input  logic        cps_im_i,
  input  logic [31:0] msr_data_i,

  input  logic  [3:0] flags_i,
  input  logic [31:0] msp_i,
  input  logic [31:0] psp_i,
  input  logic        spsel_i,

  input  logic        ipsr_we_i,
  input  logic  [5:0] ipsr_wdata_i,

  output logic        primask_o,
  output logic  [5:0] ipsr_o,
  output logic        handler_mode_o,
  output logic [31:0] xpsr_frame_o,
  output logic [31:0] mrs_data_o,

  output logic        msp_we_o,
  output logic        psp_we_o,
  output logic [31:0] sp_wdata_o,
  output logic        spsel_we_o,
  output logic        spsel_wdata_o,
  output logic        flags_we_o,
  output logic  [3:0] flags_wdata_o,

  output logic        sync_o
);

  logic primask_q;
  logic [5:0] ipsr_q;
  logic msr_en, cps_en;

  assign msr_en = exec_i && (sys_op_i == SYS_MSR);
  assign cps_en = exec_i && (sys_op_i == SYS_CPS);

  always_ff @(posedge clock) begin
    if (!reset_n)
      primask_q <= 1'b0;
    else if (cps_en)
      primask_q <= cps_im_i;
    else if (msr_en && sysm_i == 8'd16)
      primask_q <= msr_data_i[0];
  end

  always_ff @(posedge clock) begin
    if (!reset_n)
      ipsr_q <= 6'd0;
    else if (ipsr_we_i)
      ipsr_q <= ipsr_wdata_i;
  end

  assign primask_o      = primask_q;
  assign ipsr_o         = ipsr_q;
  assign handler_mode_o = |ipsr_q;

  assign xpsr_frame_o = {flags_i, 3'b0, 1'b1, 18'b0, ipsr_q};

  always_comb begin
    case (sysm_i)
      8'd0, 8'd2: mrs_data_o = {flags_i, 28'b0};
      8'd1, 8'd3: mrs_data_o = {flags_i, 22'b0, ipsr_q};
      8'd5, 8'd7: mrs_data_o = {26'b0, ipsr_q};
      8'd8:       mrs_data_o = msp_i;
      8'd9:       mrs_data_o = psp_i;
      8'd16:      mrs_data_o = {31'b0, primask_q};
      8'd20:      mrs_data_o = {30'b0, spsel_i, 1'b0};
      default:    mrs_data_o = 32'b0;
    endcase
  end

  assign msp_we_o      = msr_en && (sysm_i == 8'd8);
  assign psp_we_o      = msr_en && (sysm_i == 8'd9);
  assign sp_wdata_o    = {msr_data_i[31:2], 2'b00};
  assign spsel_we_o    = msr_en && (sysm_i == 8'd20) && !handler_mode_o;
  assign spsel_wdata_o = msr_data_i[1];
  assign flags_we_o    = msr_en && (sysm_i <= 8'd3);
  assign flags_wdata_o = msr_data_i[31:28];

  assign sync_o = exec_i && ((sys_op_i == SYS_ISB) ||
                             (msr_en && (sysm_i == 8'd8 || sysm_i == 8'd9 || sysm_i == 8'd20)));

endmodule : special_regs

`default_nettype wire
