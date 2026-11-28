`timescale 1ns/1ps
`default_nettype none

// Branch redirect decided in ID. B and BL always jump and their target is
// pc + 4 + imm, so fetch can be redirected here instead of waiting for EX.
// EX still sees them (BL writes LR there) but branch_unit does not redirect again.
module id_branch_unit
  import cpu_pkg::*;
(
  input  logic        valid_ID,
  input  decode_t     dec_ID,
  input  logic [31:0] pc_ID,
  input  logic        front_stall,       // instruction in ID is not leaving this cycle
  input  logic        branch_taken_EX,   // an older branch redirects from EX: it wins and flushes ID
  output logic        branch_taken_ID,
  output logic [31:0] branch_target_ID
);

  assign branch_target_ID = (pc_ID + 32'd4 + dec_ID.imm) & 32'hFFFF_FFFE;

  // The branch leaves ID in the same cycle (!front_stall) as the redirect.
  assign branch_taken_ID  = valid_ID && dec_ID.valid && !dec_ID.illegal && !dec_ID.halt &&
                            (dec_ID.branch == BR_IMM) && !front_stall && !branch_taken_EX;

endmodule

`default_nettype wire
