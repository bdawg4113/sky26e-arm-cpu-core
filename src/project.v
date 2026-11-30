/*
 * Copyright (c) 2026 bdawg4113
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

// Tiny Tapeout top: a multicycle ARMv6-M-style core, with memory and
// peripherals in an FPGA, reached over the pins.
// See docs/info.md for the pinout and the bus protocol.

module tt_um_bdawg4113_armv6m (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // rst_n through two flops, so it releases cleanly
  reg [1:0] reset_sync;
  always @(posedge clk) reset_sync <= {reset_sync[0], rst_n};
  wire reset_n = reset_sync[1];

  // interrupt requests through two flops: they may change at any time
  reg [2:0] irq_meta, irq_sync;
  always @(posedge clk) begin
    irq_meta <= uio_in[5:3];
    irq_sync <= irq_meta;
  end

  wire        halt, executing, req;
  wire [31:0] instr_pc;

  mc_core cpu (
      .clock      (clk),
      .reset_n    (reset_n),
      .irq_i      (irq_sync),
      .halt_o     (halt),
      .executing_o(executing),
      .pc_o       (instr_pc),
      .tx_o       (uo_out),
      .req_o      (req),
      .rx_i       (ui_in),
      .ready_i    (uio_in[1]),
      .err_i      (uio_in[2])
  );

  // PC of the instruction in execute, all ones otherwise (the testbench reads it)
  wire [31:0] pc = executing ? instr_pc : 32'hFFFF_FFFF;

  assign uio_out = {executing, halt, 5'b00000, req};
  assign uio_oe  = 8'b1100_0001;

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, uio_in[0], uio_in[7:6], pc, 1'b0};

endmodule
