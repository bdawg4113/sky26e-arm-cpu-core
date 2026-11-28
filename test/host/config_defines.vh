// config_defines.vh
`ifndef CONFIG_DEFINES_VH
`define CONFIG_DEFINES_VH

// We are actively experimenting with the question of whether to make
// the primary synthesis target a real ASIC workflow, or a FPGA
// workflow.
//
// We are encouraging some effort from students to push on performance,
// and one of the substantive differences between circuits and FPGA is
// preferred reset behavior. This macro is designed to make it easy to
// ergonomically support both resets, which gets a lot of the benefit.
//
// To use, just declare the sensitivity list as-follows:
//
//    always_ff @(posedge clk `RESET_EDGE) begin
//
`ifdef TARGET_FPGA
    `define RESET_EDGE  // Blank; sync reset adds nothing to sensitivity list
    `define RESET_SYNC  1
`else
    // Default to ASIC (Asynchronous Reset style)
    `define RESET_EDGE  or negedge reset_n
    `define RESET_ASYNC 1
`endif

// Value for signals that don't matter in the current context (e.g., a
// decoded field the current instruction doesn't use).
//
// Enum-typed signals need a cast:  op = alu_op_t'(`UNUSED);
`ifndef UNUSED
    `define UNUSED 'x
`endif

`endif // CONFIG_DEFINES_VH
