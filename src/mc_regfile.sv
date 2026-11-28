`timescale 1ns / 1ps
`default_nettype none

// r0-r12, SP (13) and LR (14): one read port, one write port. The PC lives in
// the core. Each register has its own gated clock, so there is no write mux in
// front of every flip-flop. There is no reset: the core clears all registers
// after reset.
module mc_regfile (
  input  logic        clock,
  input  logic  [3:0] raddr_i,
  output logic [31:0] rdata_o,
  input  logic        we_i,
  input  logic  [3:0] waddr_i,
  input  logic [31:0] wdata_i
);

  logic [31:0] regs [15];

  for (genvar r = 0; r < 15; r++) begin : g_reg
    logic gclk;
    mc_clock_gate u_gate (
      .clk_i (clock),
      .en_i  (we_i && (waddr_i == 4'(r))),
      .gclk_o(gclk)
    );

    if (r == 13) begin : g_sp
      // SP is always a multiple of 4
      logic [29:0] sp;
      always_ff @(posedge gclk) sp <= wdata_i[31:2];
      assign regs[r] = {sp, 2'b00};
    end else begin : g_gpr
      logic [31:0] q;
      always_ff @(posedge gclk) q <= wdata_i;
      assign regs[r] = q;
    end
  end

  // address 15 is not a register here
  assign rdata_o = (raddr_i == 4'hf) ? 32'b0 : regs[raddr_i];

endmodule : mc_regfile

`default_nettype wire
