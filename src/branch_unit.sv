`timescale 1ns/1ps
`default_nettype none

// Combinational branch resolution in EX. Compile cpu_pkg.sv first.
module branch_unit (
  input  logic                 valid_EX,
  input  logic                 fire_EX, // EX instruction may execute this cycle
  input  cpu_pkg::decode_t     ctrl,
  input  cpu_pkg::apsr_t       apsr,
  input  logic [31:0]          pc_EX, // address of this instruction, NOT fetch PC
  input  logic [31:0]          reg_target_EX, // forwarded Ra for BX/BLX
  input  logic [31:0]          alu_result_EX,  output logic                branch_taken,
  output logic [31:0]         branch_target,
  output logic [31:0]         link_value_EX
);
  import cpu_pkg::*;

  // BL returns to PC+4; BLX (register) returns to PC+2. Keep Thumb bit set.
  assign link_value_EX = (pc_EX + ((ctrl.bytes == 3'd4) ? 32'd4 : 32'd2)) | 32'd1;

  logic cond_met;
  logic redirect;
  logic alu_writes_pc;
  logic [31:0] target;

  // Only the in-scope MOV/ADD forms can write PC through the ALU.
  assign alu_writes_pc = ctrl.reg_we && (ctrl.rd == 4'hf) &&
                        !ctrl.mem_read && !ctrl.mem_write &&
                        ((ctrl.alu == A_ADD) ||
                         (ctrl.alu == A_MOV_A) || (ctrl.alu == A_MOV_B));

  always_comb begin
    case (ctrl.cond)
      4'h0: cond_met = apsr.zero;                              // EQ
      4'h1: cond_met = ~apsr.zero;                             // NE
      4'h2: cond_met = apsr.carry;                             // CS/HS
      4'h3: cond_met = ~apsr.carry;                            // CC/LO
      4'h4: cond_met = apsr.negative;                          // MI
      4'h5: cond_met = ~apsr.negative;                         // PL
      4'h6: cond_met = apsr.overflow;                          // VS
      4'h7: cond_met = ~apsr.overflow;                         // VC
      4'h8: cond_met = apsr.carry & ~apsr.zero;                // HI
      4'h9: cond_met = ~apsr.carry | apsr.zero;                // LS
      4'ha: cond_met = (apsr.negative == apsr.overflow);        // GE
      4'hb: cond_met = (apsr.negative != apsr.overflow);        // LT
      4'hc: cond_met = ~apsr.zero &
                      (apsr.negative == apsr.overflow);        // GT
      4'hd: cond_met = apsr.zero |
                      (apsr.negative != apsr.overflow);        // LE
      4'he: cond_met = 1'b1;                                   // AL
      default: cond_met = 1'b0;
    endcase
  end

  always_comb begin
    redirect = 1'b0;
    target = 32'b0;
    case (ctrl.branch)
      BR_COND: begin
        redirect = cond_met;
        target = pc_EX + 32'd4 + ctrl.imm;
      end
      BR_IMM: begin // B and BL: already redirected in ID ; EX only writes BL's link
      end
      BR_REG: begin // BX and BLX
        redirect = 1'b1;
        target = reg_target_EX;
      end
      BR_NONE: begin
        redirect = alu_writes_pc;
        if (alu_writes_pc) target = alu_result_EX;
      end
      default: begin end
    endcase

    // Match this project's Thumb-only fetch interface.
    branch_target = target & 32'hffff_fffe;
    branch_taken = valid_EX && fire_EX && ctrl.valid &&
                   !ctrl.illegal && !ctrl.halt && redirect;
  end
endmodule

`default_nettype wire
