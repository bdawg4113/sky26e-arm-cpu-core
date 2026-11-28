`timescale 1ns / 1ps
`default_nettype none

module alu
  import cpu_pkg::*;
(
    input  alu_op_e        alu_op_i,
    input  logic    [31:0] a_i,
    input  logic    [31:0] b_i,
    input  apsr_t          apsr_i,    // Current flags
    output logic    [31:0] result_o,
    output apsr_t          apsr_o     // New flags
);

  // adder logic 
  logic [31:0] add_x, add_y;  // -- 2 registers to be added
  logic        add_cin;       // -- carry in bit
  logic [32:0] add_sum;       // -- sum
  logic        add_overflow;  // -- overflow bit

  always_comb begin
    add_x   = a_i;
    add_y   = b_i;
    add_cin = 1'b0;

    case (alu_op_i)
      AluAdc: add_cin = apsr_i.carry;
      AluAdd: ;               // add just adds these 2 tegether
      AluSbc: begin
        add_y   = ~b_i;       // take the inverse of one reg (in this case b) and adds it to the result
        add_cin = apsr_i.carry; 
      end
      AluSub: begin
        add_y   = ~b_i;
        add_cin = 1'b1;
      end
      AluRsb: begin
        add_x   = b_i;
        add_y   = ~a_i;
        add_cin = 1'b1;
      end
      default: ;
    endcase

    add_sum = {1'b0, add_x} + {1'b0, add_y} + {32'b0, add_cin};
    // Signed overflow: operands have the same sign but the result sign differs
    add_overflow = ~(add_x[31] ^ add_y[31]) & (add_x[31] ^ add_sum[31]);
  end

  // flag logic
  logic        set_nz;  // update N and Z from the result
  logic        set_c;  // update C with c_val
  logic        set_v;  // update V with v_val
  logic        c_val;
  logic        v_val;

  // Shifter: a 32-bit rotator plus a mask. LSL/LSR/ASR are a rotate with the wrapped-around bits
  // replaced by 0 (or the sign bit for ASR); 
  logic [ 7:0] shift_amount;
  logic        shift_big;     // 33 or more: every bit is shifted out (not for ROR)
  logic [ 5:0] shift_s;       // size of shifter stuck to 32
  logic [ 4:0] rot_amount;
  logic [31:0] rot, keep, fs_result;
  logic        fill, fs_carry;

  assign shift_amount = b_i[7:0];  // only the bottom byte of Rm is used (ARM ARM)
  assign shift_big    = shift_amount > 8'd32;
  assign shift_s      = shift_big ? 6'd32 : shift_amount[5:0];
  assign rot_amount   = (alu_op_i == AluLsl) ? -shift_amount[4:0] : shift_amount[4:0];  // LSL = rotate left
  assign fill         = (alu_op_i == AluAsr) && a_i[31];
  assign keep         = (alu_op_i == AluLsl) ? (32'hFFFF_FFFF << shift_s) : (32'hFFFF_FFFF >> shift_s);

  always_comb begin
    rot = a_i;
    for (int k = 0; k < 5; k++)
      if (rot_amount[k]) rot = (rot >> (1 << k)) | (rot << (32 - (1 << k)));
    fs_result = (alu_op_i == AluRor) ? rot : (rot & keep) | ({32{fill}} & ~keep);
    fs_carry  = (alu_op_i == AluRor) ? rot[31]
              : shift_big            ? fill
              : (alu_op_i == AluLsl) ? rot[0] : rot[31];
  end

  always_comb begin
    result_o = 32'b0;
    set_nz   = 1'b0;
    set_c    = 1'b0;
    set_v    = 1'b0;
    c_val    = 1'b0;
    v_val    = 1'b0;

    case (alu_op_i)
      // Add/Subtract Logic
      AluAdc, AluAdd, AluSbc, AluSub, AluRsb: begin
        result_o = add_sum[31:0];
        set_nz   = 1'b1;
        set_c    = 1'b1;
        set_v    = 1'b1;
        c_val    = add_sum[32];
        v_val    = add_overflow;
      end

      // Bitwise operation logic 
      AluAnd: begin
        result_o = a_i & b_i;
        set_nz   = 1'b1;
      end
      AluBic: begin
        result_o = a_i & ~b_i;
        set_nz   = 1'b1;
      end
      AluEor: begin
        result_o = a_i ^ b_i;
        set_nz   = 1'b1;
      end
      AluOrr: begin
        result_o = a_i | b_i;
        set_nz   = 1'b1;
      end
      AluMvn: begin
        result_o = ~b_i;
        set_nz   = 1'b1;
      end

      // ---------------- Move ----------------
      AluMov: begin
        result_o = b_i;
        set_nz   = 1'b1;
      end

      // Shift Logic: 
      // A zero amount (bottom byte of b) leaves the value and C untouched; N/Z still update.
      AluAsr, AluLsl, AluLsr, AluRor: begin
        result_o = a_i;
        set_nz   = 1'b1;
        if (shift_amount != 8'd0) begin
          set_c    = 1'b1;
          result_o = fs_result;
          c_val    = fs_carry;
        end
      end

      // byte reversal
      AluRev:   result_o = {b_i[7:0], b_i[15:8], b_i[23:16], b_i[31:24]};       // Simple byte reversal: 
      AluRev16: result_o = {b_i[23:16], b_i[31:24], b_i[7:0], b_i[15:8]};       // byte reverse with a 16 bit offset
      AluRevsh: result_o = {{16{b_i[7]}}, b_i[7:0], b_i[15:8]};                 // Byte reverse signed halfword reverse byte in the lower 16 bit half word

      // extend
      AluSxtb: result_o = {{24{b_i[7]}}, b_i[7:0]};     // sign extend 8 bits from a reg and writes result to destination
      AluSxth: result_o = {{16{b_i[15]}}, b_i[15:0]};   // sign extend 16 bits from a reg and writes result to a destination
      AluUxtb: result_o = {24'b0, b_i[7:0]};            // unsigned extend 8 bits from a reg and writes to a destination 
      AluUxth: result_o = {16'b0, b_i[15:0]};           // unsigned extend 16 bits from a reg and writes result to desintation

      // Undefined opcodes: result 0, flags preserved
      default: result_o = 32'b0;
    endcase

    // Set flags to their appropriate values. 
    apsr_o = apsr_i;
    if (set_nz) begin
      apsr_o.negative = result_o[31];
      apsr_o.zero     = (result_o == 32'b0);
    end
    if (set_c) apsr_o.carry = c_val;
    if (set_v) apsr_o.overflow = v_val;
  end

endmodule : alu
