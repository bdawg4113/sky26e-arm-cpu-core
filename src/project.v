/*
 * Copyright (c) 2026 bdawg4113
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

// Tiny Tapeout top: a 5-stage ARMv6-M-style core, with its AHB-Lite bus
// carried over the pins to memory and peripherals in an FPGA.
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

  // interrupt lines through two flops
  reg [2:0] irq_meta, irq_sync;
  always @(posedge clk) begin
    if (!reset_n) begin
      irq_meta <= 3'b000;
      irq_sync <= 3'b000;
    end else begin
      irq_meta <= uio_in[5:3];
      irq_sync <= irq_meta;
    end
  end

  wire        halt;
  wire [31:0] pc;
  wire [31:0] haddr, hwdata, hrdata;
  wire  [1:0] htrans;
  wire        hwrite, hready, hresp;
  wire  [2:0] hsize, hburst;
  wire  [3:0] hprot;
  wire        hmastlock;

  cpu_core cpu (
      .clock      (clk),
      .reset_n    (reset_n),
      .halt_o     (halt),
      .pc_o       (pc),
      .haddr_o    (haddr),
      .htrans_o   (htrans),
      .hwrite_o   (hwrite),
      .hsize_o    (hsize),
      .hburst_o   (hburst),
      .hprot_o    (hprot),
      .hmastlock_o(hmastlock),
      .hwdata_o   (hwdata),
      .hrdata_i   (hrdata),
      .hready_i   (hready),
      .hresp_i    (hresp),
      .irq_i      (irq_sync)
  );

  wire req;

  ahb_pin_bridge bridge (
      .clock   (clk),
      .reset_n (reset_n),
      .haddr_i (haddr),
      .htrans_i(htrans),
      .hsize_i (hsize),
      .hprot_i (hprot),
      .hwrite_i(hwrite),
      .hwdata_i(hwdata),
      .hrdata_o(hrdata),
      .hready_o(hready),
      .hresp_o (hresp),
      .tx_o    (uo_out),
      .req_o   (req),
      .rx_i    (ui_in),
      .ready_i (uio_in[1]),
      .err_i   (uio_in[2])
  );

  // halt stays on once the core has asserted it
  reg halted;
  always @(posedge clk) begin
    if (!reset_n) halted <= 1'b0;
    else if (halt) halted <= 1'b1;
  end

  // high while an instruction is in execute
  wire executing = (pc != 32'hFFFF_FFFF);

  assign uio_out = {executing, halt | halted, 5'b00000, req};
  assign uio_oe  = 8'b1100_0001;

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, uio_in[0], uio_in[7:6], hburst, hmastlock, 1'b0};

endmodule
