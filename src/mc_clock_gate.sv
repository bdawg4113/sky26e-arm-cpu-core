`timescale 1ns / 1ps
`default_nettype none

// Glitch-free clock gate: gclk_o pulses on the next rising edge only if en_i
// was high while the clock was low. Synthesis uses the sky130 cell; simulation
// (+define+SIM) uses the same behaviour written out.
module mc_clock_gate (
  input  logic clk_i,
  input  logic en_i,
  output logic gclk_o
);

`ifdef SIM
  logic en_latched;
  always_latch begin
    if (!clk_i) en_latched <= en_i;
  end
  assign gclk_o = clk_i & en_latched;
`else
  sky130_fd_sc_hd__dlclkp_1 u_icg (
    .CLK (clk_i),
    .GATE(en_i),
    .GCLK(gclk_o)
  );
`endif

endmodule : mc_clock_gate

`default_nettype wire
