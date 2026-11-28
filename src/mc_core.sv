`timescale 1ns / 1ps
`default_nettype none

// Multicycle ARMv6-M-style core: one instruction at a time, one ALU, one
// register read port. An instruction goes
//
//   FETCH (FETCH2) -> DECODE -> EXECUTE -> (MEM) -> (WB)
//
// and PUSH, POP, LDM and STM move one register at a time.
//
// Not here yet: exceptions and interrupts, SysTick, SVC, CPS, MRS and MSR.
// Those, and any fault, stop the core.
module mc_core
  import cpu_pkg::*;
(
  input  logic        clock,
  input  logic        reset_n,

  output logic        halt_o,       // stays high until reset
  output logic        executing_o,  // one cycle per instruction
  output logic [31:0] pc_o,         // address of that instruction

  // pins
  output logic  [7:0] tx_o,
  output logic        req_o,
  input  logic  [7:0] rx_i,
  input  logic        ready_i,
  input  logic        err_i
);

  typedef enum logic [4:0] {
    S_CLEAR,                                // write 0 to every register
    S_VSP, S_VSPW, S_VPC, S_VPCJ,           // vector table: SP, then PC
    S_FETCH, S_FETCH2, S_DECODE, S_EXEC, S_MEM, S_WB,
    S_MSTART, S_MSP, S_MXFER, S_MWB, S_MINC, S_MEND, S_MBASE,
    S_HALT
  } state_t;
  state_t state;

  logic [30:0] pc;          // bits 31:1
  logic [31:0] ir;          // [15:0] first halfword, [31:16] second
  logic [31:0] opa;         // ALU operand A, branch target, block-transfer pointer
  logic [31:0] res;         // ALU result, load data, register write data
  logic  [3:0] idx;         // register counter (clear, block transfers)
  apsr_t       apsr;

  decode_t dec;
  /* verilator lint_off PINCONNECTEMPTY */
  decoder u_decoder (.instr(ir), .dec(dec));
  /* verilator lint_on PINCONNECTEMPTY */

  logic is_branch_imm, is_branch;
  assign is_branch_imm = (dec.branch == BR_IMM) || (dec.branch == BR_COND);
  assign is_branch     = (dec.branch != BR_NONE);

  // ------------------------------------------------------------------ PC adder
  // pc + 2 (second halfword) or pc + 4 (reading r15), and the next instruction
  logic [31:0] pc_full, pc_plus;
  assign pc_full = {pc, 1'b0};
  assign pc_plus = pc_full + ((state == S_FETCH2) ? 32'd2 : 32'd4);

  logic [31:0] next_instr;
  assign next_instr = pc_full + {29'b0, dec.bytes};

  // ------------------------------------------------------- block transfer list
  // slots 0-7 are r0-r7; slot 8 is LR for PUSH and PC for POP
  logic [8:0] list;
  logic [3:0] slot_count, cur_reg;
  logic       slot_used, base_in_list;
  assign list = {dec.multi_is_stack & ir[8], ir[7:0]};
  always_comb begin
    slot_count = 4'd0;
    for (int k = 0; k < 9; k++) slot_count = slot_count + {3'b0, list[k]};
  end
  assign slot_used    = (idx < 4'd9) && list[idx];
  assign cur_reg      = !idx[3] ? idx : (dec.multi_is_push ? 4'd14 : 4'd15);
  assign base_in_list = !dec.multi_is_stack && list[{1'b0, dec.multi_base_reg[2:0]}];

  // ------------------------------------------------------------- register file
  logic  [3:0] raddr, waddr;
  logic [31:0] rf_rdata, rdata;
  logic        rf_we;

  always_comb begin
    case (state)
      S_EXEC:  raddr = dec.rb;
      S_MEM:   raddr = dec.st2 ? dec.rt : dec.rb;
      S_MXFER: raddr = cur_reg;
      default: raddr = dec.ra;
    endcase
  end
  assign rdata = (raddr == 4'hf) ? pc_plus : rf_rdata;

  always_comb begin
    rf_we = 1'b0;
    waddr = dec.rd;
    case (state)
      S_CLEAR: begin rf_we = 1'b1; waddr = idx; end
      S_VSPW:  begin rf_we = 1'b1; waddr = 4'd13; end
      S_WB:    rf_we = 1'b1;
      S_MSP:   begin rf_we = 1'b1; waddr = 4'd13; end
      S_MWB:   begin rf_we = (cur_reg != 4'hf); waddr = cur_reg; end
      S_MBASE: begin rf_we = 1'b1; waddr = dec.multi_base_reg; end
      default: ;
    endcase
  end

  mc_regfile u_regfile (
    .clock  (clock),
    .raddr_i(raddr),
    .rdata_o(rf_rdata),
    .we_i   (rf_we),
    .waddr_i(waddr),
    .wdata_i(res)
  );

  // ----------------------------------------------------------------------- ALU
  alu_op_e     alu_op;
  logic [31:0] alu_b, alu_y;
  apsr_t       alu_flags;

  always_comb begin
    alu_op = AluAdd;
    alu_b  = 32'd4;                                   // pointer += 4
    case (state)
      S_EXEC: begin
        if (!is_branch_imm) alu_op = dec_to_alu(dec.alu);
        alu_b = (dec.b_imm || is_branch_imm) ? dec.imm : rdata;
      end
      S_MSTART: begin                                 // PUSH: SP - 4 * count
        alu_op = AluSub;
        alu_b  = {26'b0, slot_count, 2'b00};
      end
      default: ;
    endcase
  end

  alu u_alu (
    .alu_op_i(alu_op),
    .a_i     (opa),
    .b_i     (alu_b),
    .apsr_i  (apsr),
    .result_o(alu_y),
    .apsr_o  (alu_flags)
  );

  // ---------------------------------------------------------------- conditions
  logic cond_met;
  always_comb begin
    case (dec.cond[3:1])
      3'd0:    cond_met = apsr.zero;                                     // EQ NE
      3'd1:    cond_met = apsr.carry;                                    // CS CC
      3'd2:    cond_met = apsr.negative;                                 // MI PL
      3'd3:    cond_met = apsr.overflow;                                 // VS VC
      3'd4:    cond_met = apsr.carry & ~apsr.zero;                       // HI LS
      3'd5:    cond_met = (apsr.negative == apsr.overflow);              // GE LT
      3'd6:    cond_met = ~apsr.zero & (apsr.negative == apsr.overflow); // GT LE
      default: cond_met = 1'b1;
    endcase
    if (dec.cond[0] && dec.cond[3:1] != 3'd7) cond_met = ~cond_met;
  end

  // ----------------------------------------------------------------------- bus
  logic        bus_start, bus_write, bus_fetch, byte_valid, bus_done, bus_error;
  logic  [1:0] bus_size, byte_index;
  logic [31:0] bus_addr;
  logic  [7:0] rx;
  logic        misaligned;

  // checked on the address while the ALU computes it
  assign misaligned = (dec.mem_read || dec.mem_write) &&
                      ((dec.mem_size == 2'b10 && alu_y[1:0] != 2'b00) ||
                       (dec.mem_size == 2'b01 && alu_y[0]));

  always_comb begin
    bus_start = 1'b0;
    bus_write = 1'b0;
    bus_fetch = 1'b0;
    bus_size  = 2'b10;
    bus_addr  = opa;
    case (state)
      S_VSP, S_VPC: begin bus_start = 1'b1; bus_fetch = 1'b1; end
      S_FETCH:  begin bus_start = 1'b1; bus_fetch = 1'b1; bus_size = 2'b01; bus_addr = pc_full; end
      S_FETCH2: begin bus_start = 1'b1; bus_fetch = 1'b1; bus_size = 2'b01; bus_addr = pc_plus; end
      S_MEM: begin
        bus_start = 1'b1;
        bus_write = dec.mem_write;
        bus_size  = dec.mem_size;
        bus_addr  = res;
      end
      S_MXFER: begin
        bus_start = slot_used;
        bus_write = !dec.multi_is_load;
      end
      default: ;
    endcase
  end

  mc_pin_bus u_bus (
    .clock       (clock),
    .reset_n     (reset_n),
    .start_i     (bus_start),
    .write_i     (bus_write),
    .fetch_i     (bus_fetch),
    .size_i      (bus_size),
    .addr_i      (bus_addr),
    .wdata_i     (rdata),
    .byte_valid_o(byte_valid),
    .byte_index_o(byte_index),
    .rx_o        (rx),
    .done_o      (bus_done),
    .error_o     (bus_error),
    .tx_o        (tx_o),
    .req_o       (req_o),
    .rx_i        (rx_i),
    .ready_i     (ready_i),
    .err_i       (err_i)
  );

  // Read data: byte k fills lane k, and the lanes above it with the extension,
  // so a byte or halfword load ends up zero or sign extended.
  logic [31:0] load_value;
  logic        sign;
  assign sign = (state == S_MEM) && dec.load_signed && rx[7];
  for (genvar k = 0; k < 4; k++) begin : g_lane
    assign load_value[8*k +: 8] = (byte_index == 2'(k)) ? rx
                                : (byte_index <  2'(k)) ? {8{sign}}
                                : res[8*k +: 8];
  end

  // ------------------------------------------------------------------- control
  logic illegal_here, bad_target;
  assign illegal_here = !dec.valid ||
                        (dec.sys_op != SYS_NONE && dec.sys_op != SYS_ISB);
  assign bad_target   = (dec.branch == BR_REG) && !opa[0];

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      state <= S_CLEAR;
      idx   <= 4'd0;
      apsr  <= '0;
      pc    <= '0;
      res   <= '0;
      opa   <= '0;
    end else begin
      if (byte_valid && state != S_FETCH && state != S_FETCH2) res <= load_value;

      case (state)
        S_CLEAR: begin
          idx <= idx + 4'd1;
          if (idx == 4'd14) state <= S_VSP;
        end

        S_VSP: if (bus_done) state <= S_VSPW;
        S_VSPW: begin opa <= alu_y; state <= S_VPC; end
        S_VPC: if (bus_done) state <= S_VPCJ;
        S_VPCJ: begin
          pc <= res[31:1];
          if (res[0]) state <= S_FETCH;
          else        state <= S_HALT;
        end

        S_FETCH: if (bus_done) begin
          // 11101, 11110 and 11111 start a 32-bit instruction
          if (rx[7:5] == 3'b111 && rx[4:3] != 2'b00) state <= S_FETCH2;
          else                                        state <= S_DECODE;
        end
        S_FETCH2: if (bus_done) state <= S_DECODE;

        S_DECODE: begin
          // r15 as an operand reads PC + 4, word aligned for ADR and LDR literal
          if (is_branch_imm || (!dec.multi && dec.ra == 4'hf))
            opa <= {pc_plus[31:2], pc_plus[1] & ~dec.pc_align, 1'b0};
          else
            opa <= rdata;
          if (dec.valid && dec.multi) state <= S_MSTART;
          else                        state <= S_EXEC;
        end

        S_EXEC: begin
          if (dec.halt || illegal_here || bad_target || misaligned) begin
            state <= S_HALT;
          end else begin
            res <= dec.link ? (next_instr | 32'd1) : alu_y;
            apsr <= (alu_flags & dec.flags_mask) | (apsr & ~dec.flags_mask);

            if (dec.branch == BR_REG)                          pc <= opa[31:1];
            else if (dec.branch == BR_IMM)                     pc <= alu_y[31:1];
            else if (dec.branch == BR_COND && cond_met)        pc <= alu_y[31:1];
            else if (!is_branch && dec.reg_we && !dec.mem_read && dec.rd == 4'hf)
                                                               pc <= alu_y[31:1];
            else                                               pc <= next_instr[31:1];

            if (dec.mem_read || dec.mem_write)       state <= S_MEM;
            else if (dec.reg_we && dec.rd != 4'hf)   state <= S_WB;
            else                                     state <= S_FETCH;
          end
        end

        S_MEM: begin
          if (bus_done) begin
            if (dec.mem_read) state <= S_WB;
            else              state <= S_FETCH;
          end
        end

        S_WB: state <= S_FETCH;

        S_MSTART: begin
          idx <= 4'd0;
          pc  <= next_instr[31:1];
          if (opa[1:0] != 2'b00) begin
            state <= S_HALT;
          end else if (dec.multi_is_push) begin
            opa   <= alu_y;
            res   <= alu_y;
            state <= S_MSP;
          end else begin
            state <= S_MXFER;
          end
        end
        S_MSP: state <= S_MXFER;

        S_MXFER: begin
          if (idx == 4'd9)     state <= S_MEND;
          else if (!slot_used) idx <= idx + 4'd1;
          else if (bus_done) begin
            if (dec.multi_is_load) state <= S_MWB;
            else                   state <= S_MINC;
          end
        end
        S_MWB: begin
          if (cur_reg == 4'hf) begin
            pc    <= res[31:1];
            if (res[0]) state <= S_MINC;
            else        state <= S_HALT;
          end else begin
            state <= S_MINC;
          end
        end
        S_MINC: begin
          opa   <= alu_y;
          idx   <= idx + 4'd1;
          state <= S_MXFER;
        end
        S_MEND: begin
          // PUSH wrote SP at the start; LDM with its base in the list keeps the load
          if (dec.multi_is_push || (dec.multi_is_load && base_in_list)) begin
            state <= S_FETCH;
          end else begin
            res   <= opa;
            state <= S_MBASE;
          end
        end
        S_MBASE: state <= S_FETCH;

        S_HALT: ;
        default: state <= S_HALT;
      endcase

      if (bus_error) state <= S_HALT;
    end
  end

  // the instruction register fills a byte at a time
  always_ff @(posedge clock) begin
    if (byte_valid && state == S_FETCH) begin
      if (byte_index[0]) ir[15:8]  <= rx;
      else               ir[7:0]   <= rx;
    end
    if (byte_valid && state == S_FETCH2) begin
      if (byte_index[0]) ir[31:24] <= rx;
      else               ir[23:16] <= rx;
    end
  end

  assign halt_o      = (state == S_HALT);
  assign executing_o = (state == S_EXEC) || (state == S_MSTART);
  assign pc_o        = pc_full;

endmodule : mc_core

`default_nettype wire
