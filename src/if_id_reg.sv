`timescale 1ns / 1ps
`default_nettype none

module if_id_reg (
  input  logic        clock,
  input  logic        reset_n,
  input  logic        flush,
  input  logic        stall,

  input  logic [31:0] pc_IF,
  input  logic [31:0] pc_2_IF,
  input  logic [31:0] pc_4_IF,
  input  logic [31:0] instruction_IF,
  input  logic        valid_IF,         // fetch has a real instruction this cycle
  input  logic        fault_IF,         // fetch failed: bus error, or Thumb bit clear

  output logic [31:0] pc_ID,
  output logic [31:0] pc_2_ID,
  output logic [31:0] pc_4_ID,
  output logic [31:0] instruction_ID,
  output logic        valid_ID,         // 0: bubble (reset, flush, or fetch had nothing)
  output logic        fault_ID
);

  always_ff @(posedge clock) begin : IF_ID_REG
    if (!reset_n || flush) begin
      instruction_ID <= 32'hBF00_BF00;  // NOP on reset or branch flush
      pc_ID          <= '0;             // A instruction's PC is assigned to pc_o when it reaches the EX stage.
                                        // Before the first instruction gets to EX, pc_o stays 0. The PC of the first
                                        // instruction (the reset PC) is also at 0,then the 2nd will be pc+2
      pc_2_ID        <= '0;
      pc_4_ID        <= '0;
      valid_ID       <= 1'b0;
      fault_ID       <= 1'b0;
    end 
    else if(!stall) begin
      pc_ID          <= pc_IF;
      pc_2_ID        <= pc_2_IF;
      pc_4_ID        <= pc_4_IF;
      instruction_ID <= instruction_IF;
      valid_ID       <= valid_IF;
      fault_ID       <= fault_IF;
    end
  end : IF_ID_REG

endmodule : if_id_reg
