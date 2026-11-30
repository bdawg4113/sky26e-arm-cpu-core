`timescale 1ns / 1ps
`default_nettype none

// Multicycle ARMv6-M-style core: one instruction at a time, one ALU, one
// register read port. An instruction goes
//
//   FETCH (FETCH2) -> DECODE -> READ A -> READ B -> EXECUTE -> (MEM) -> (WB)
//
// and PUSH, POP, LDM and STM move one register at a time. MUL takes 32 more
// cycles, shifting and adding in the one ALU.
//
// Between instructions (S_NEXT) a pending interrupt may be taken. Exception
// entry and return are more steps of the same state machine: they use the same
// ALU, register port and bus. Interrupts all have the same priority, so only a
// fault (HardFault) preempts a handler. A fault inside HardFault stops the core.
module mc_core
  import cpu_pkg::*;
(
  input  logic        clock,
  input  logic        reset_n,
  input  logic  [2:0] irq_i,        // already synchronous to clock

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

  typedef enum logic [5:0] {
    S_CLEAR,                                // write 0 to every register
    S_VSP, S_VSPW, S_VPC, S_VPCJ,           // vector table: SP, then PC
    S_NEXT, S_FETCH, S_FETCH2, S_DECODE, S_READ, S_READB, S_EXEC, S_MEM, S_WB, S_MUL, S_SLEEP,
    S_MSTART, S_MXFER, S_MWB, S_MINC, S_MEND, S_MBASE,
    S_TRAP,                                 // a fault or SVC asks for its exception
    // entry: read the vector, push the frame, set SP and LR, jump
    S_EVEC, S_ESAVE, S_EFRAME, S_EPUSH, S_EINC, S_ESUB, S_ESP, S_ELR, S_EJMP,
    // return: pop the frame, set SP
    S_RSTART, S_RPOP, S_RWB, S_RINC, S_RFIN, S_RSP,
    S_HALT
  } state_t;
  state_t state;

  logic [30:0] pc;          // bits 31:1
  logic [31:0] ir;          // [15:0] first halfword, [31:16] second; during
                            // exception entry the vector, during return the PC
  logic [31:0] opa;         // ALU operand A, branch target, block-transfer pointer
  logic [31:0] res;         // ALU result, load data, register write data
  logic [31:0] opb;         // register operand B, read before the ALU needs it
  logic  [4:0] idx;         // counter: clear, block transfers, frames, multiply
  apsr_t       apsr;

  logic        tbit;        // Thumb state; running with it clear is a fault
  logic        spsel;       // CONTROL.SPSEL: Thread mode uses PSP
  logic        event_q;     // the event register of WFE and SEV
  logic        svc_q;       // S_TRAP is for SVC, not a fault
  logic  [5:0] num;         // exception being entered
  logic        realign;     // entry moved SP down 4 more to align the frame
  logic        ret_pending; // a POP loaded an EXC_RETURN
  logic        ret_ok;      // ...or BX did; it is one of the three allowed values
  logic        ret_psp;     // the frame to pop is on the process stack
  logic        systick_hit; // this load or store is for SysTick

  logic        primask;
  logic  [5:0] ipsr;
  logic        handler_mode, use_psp;
  assign use_psp = spsel && !handler_mode;

  // an EXC_RETURN, and one of the three that are allowed
  function automatic logic exc_return_ok(input logic [31:0] v);
    return v == 32'hFFFF_FFF1 || v == 32'hFFFF_FFF9 || v == 32'hFFFF_FFFD;
  endfunction

  // The decoder's output is kept in flip-flops: decoding, reading a register and
  // the ALU don't fit in one clock. Nothing else is fed by dec_now.
  decode_t dec_now, dec;
  /* verilator lint_off PINCONNECTEMPTY */
  decoder u_decoder (.instr(ir), .dec(dec_now));
  /* verilator lint_on PINCONNECTEMPTY */
  always_ff @(posedge clock) if (state == S_DECODE) dec <= dec_now;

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
  logic       slot_used, base_in_list, pops_pc;
  assign list = {dec.multi_is_stack & ir[8], ir[7:0]};
  // counted in S_READ and kept, so the count is not in front of the ALU
  logic [3:0] count_now;
  always_comb begin
    count_now = 4'd0;
    for (int k = 0; k < 9; k++) count_now = count_now + {3'b0, list[k]};
  end
  always_ff @(posedge clock) if (state == S_READ) slot_count <= count_now;
  assign slot_used    = (idx < 5'd9) && list[idx[3:0]];
  assign cur_reg      = !idx[3] ? idx[3:0] : (dec.multi_is_push ? 4'd14 : 4'd15);
  assign base_in_list = !dec.multi_is_stack && list[{1'b0, dec.multi_base_reg[2:0]}];
  assign pops_pc      = dec.multi_is_stack && dec.multi_is_load && ir[8];

  // an exception frame is r0 r1 r2 r3 r12 lr pc xPSR
  logic [3:0] frame_reg;
  assign frame_reg = (idx[2:0] == 3'd4) ? 4'd12 : (idx[2:0] == 3'd5) ? 4'd14 : {1'b0, idx[2:0]};

  // ------------------------------------------------------------- register file
  // raddr and waddr name architectural registers; 13 is the stack pointer in
  // use, which is entry 13 (MSP) or 15 (PSP) of the register file
  logic  [3:0] raddr, waddr, raddr_phys, waddr_phys;
  logic [31:0] rf_rdata, rdata;
  logic        rf_we;
  logic        msr_msp, msr_psp;

  always_comb begin
    case (state)
      S_READB: raddr = dec.rb;
      S_EXEC:  raddr = 4'd13;                  // MRS of MSP or PSP
      S_MEM:   raddr = dec.st2 ? dec.rt : dec.rb;
      S_MXFER: raddr = cur_reg;
      S_ESAVE, S_RSTART: raddr = 4'd13;
      S_EPUSH: raddr = frame_reg;
      default: raddr = dec.ra;               // S_READ
    endcase
  end

  always_comb begin
    raddr_phys = raddr;
    if (state == S_EXEC)
      raddr_phys = (dec.sysm == 8'd9) ? 4'd15 : 4'd13;     // MRS MSP or PSP
    else if (state == S_RSTART)
      raddr_phys = ret_psp ? 4'd15 : 4'd13;
    else if (raddr == 4'd13)
      raddr_phys = use_psp ? 4'd15 : 4'd13;
  end

  // r15 as an operand is the PC, which is not in the register file
  assign rdata = (raddr == 4'hf) ? pc_plus : rf_rdata;

  always_comb begin
    rf_we = 1'b0;
    waddr = dec.rd;
    case (state)
      S_CLEAR: begin rf_we = 1'b1; waddr = idx[3:0]; end
      S_VSPW:  begin rf_we = 1'b1; waddr = 4'd13; end
      S_WB:    rf_we = 1'b1;
      S_MWB:   begin rf_we = (cur_reg != 4'hf); waddr = cur_reg; end
      S_MBASE: begin rf_we = 1'b1; waddr = dec.multi_base_reg; end
      S_ESP:   begin rf_we = 1'b1; waddr = 4'd13; end
      S_ELR:   begin rf_we = 1'b1; waddr = 4'd14; end
      S_RWB:   begin rf_we = (idx < 5'd6); waddr = frame_reg; end
      S_RSP:   begin rf_we = 1'b1; waddr = 4'd13; end
      default: ;
    endcase
  end

  always_comb begin
    waddr_phys = waddr;
    if (state == S_CLEAR)
      waddr_phys = waddr;
    else if (state == S_RSP)
      waddr_phys = ret_psp ? 4'd15 : 4'd13;
    else if (state == S_WB && dec.sys_op == SYS_MSR)
      waddr_phys = (dec.sysm == 8'd9) ? 4'd15 : 4'd13;     // MSR MSP or PSP
    else if (waddr == 4'd13)
      waddr_phys = use_psp ? 4'd15 : 4'd13;
  end

  mc_regfile u_regfile (
    .clock  (clock),
    .raddr_i(raddr_phys),
    .rdata_o(rf_rdata),
    .we_i   (rf_we),
    .waddr_i(waddr_phys),
    .wdata_i(res)
  );

  // ----------------------------------------------------------------------- ALU
  alu_op_e     alu_op;
  logic [31:0] alu_a, alu_b, alu_y;
  apsr_t       alu_flags;

  // MUL goes from the top bit of opa down: res = 2 * res + (bit ? Rn : 0)
  assign alu_a = (state == S_MUL) ? {res[30:0], 1'b0} : opa;

  always_comb begin
    alu_op = AluAdd;
    alu_b  = 32'd4;                                   // pointer += 4
    case (state)
      S_EXEC: begin
        if (!is_branch_imm) alu_op = dec_to_alu(dec.alu);
        alu_b = (dec.b_imm || is_branch_imm) ? dec.imm : opb;
      end
      S_MUL: alu_b = opa[31] ? opb : 32'd0;
      S_MSTART, S_MEND: begin                         // PUSH: SP - 4 * count
        alu_op = AluSub;
        alu_b  = {26'b0, slot_count, 2'b00};
      end
      S_EFRAME, S_ESUB: begin                         // the 32-byte frame
        alu_op = AluSub;
        alu_b  = 32'd32;
      end
      S_RFIN: alu_b = {29'b0, res[9], 2'b00};         // undo the realignment
      default: ;
    endcase
  end

  alu u_alu (
    .alu_op_i(alu_op),
    .a_i     (alu_a),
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

  // ------------------------------------------------- special registers, SysTick
  logic        exec_ok;     // an instruction takes effect in this cycle
  logic [31:0] mrs_data, sr_sp_wdata;
  logic        sr_spsel_we, sr_spsel_wdata, sr_flags_we;
  logic  [3:0] sr_flags_wdata;
  logic        ipsr_we;
  logic  [5:0] ipsr_wdata;

  assign ipsr_we    = (state == S_EJMP) || (state == S_RFIN);
  assign ipsr_wdata = (state == S_EJMP) ? num : res[5:0];

  /* verilator lint_off PINCONNECTEMPTY */
  special_regs u_special_regs (
    .clock         (clock),
    .reset_n       (reset_n),
    .exec_i        (exec_ok),
    .sys_op_i      (dec.sys_op),
    .sysm_i        (dec.sysm),
    .cps_im_i      (dec.imm[0]),
    .msr_data_i    (opa),
    .flags_i       (apsr),
    .msp_i         (rf_rdata),
    .psp_i         (rf_rdata),
    .spsel_i       (spsel),
    .ipsr_we_i     (ipsr_we),
    .ipsr_wdata_i  (ipsr_wdata),
    .primask_o     (primask),
    .ipsr_o        (ipsr),
    .handler_mode_o(handler_mode),
    .xpsr_frame_o  (),
    .mrs_data_o    (mrs_data),
    .msp_we_o      (msr_msp),
    .psp_we_o      (msr_psp),
    .sp_wdata_o    (sr_sp_wdata),
    .spsel_we_o    (sr_spsel_we),
    .spsel_wdata_o (sr_spsel_wdata),
    .flags_we_o    (sr_flags_we),
    .flags_wdata_o (sr_flags_wdata),
    .sync_o        ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // SysTick is on the chip, at 0xE000_E010. systick_hit is set in S_EXEC from the
  // address, which res holds during S_MEM.
  logic        systick_irq;
  logic [31:0] systick_rdata;

  systick u_systick (
    .clk     (clock),
    .rst_n   (reset_n),
    .sel     (state == S_MEM && systick_hit),
    .write   (dec.mem_write),
    .addr    (res[3:2]),
    .wdata   (rdata),
    .rdata   (systick_rdata),
    .tick_irq(systick_irq)
  );

  // ---------------------------------------------------------------- exceptions
  logic       bus_error;
  logic       exc_valid, lockup, irq_waiting, exc_accept;
  logic [5:0] exc_num;
  logic       entry_failed;  // a bus error while entering

  assign exc_accept   = exc_valid && (state == S_NEXT || state == S_TRAP);
  assign entry_failed = bus_error && (state == S_EVEC || state == S_EPUSH);

  exception_controller u_exception_controller (
    .clock             (clock),
    .reset_n           (reset_n),
    .primask_i         (primask),
    .systick_i         (systick_irq),
    .irq_i             (irq_i),
    .fault_i           (state == S_TRAP && !svc_q),
    .svc_i             (state == S_TRAP && svc_q),
    .irq_boundary_i    (state == S_NEXT),
    .entry_accept_i    (exc_accept),
    // a failed entry is taken back, so that it doesn't stay active
    .return_commit_i   (state == S_RFIN || entry_failed),
    .return_exception_i(entry_failed ? num : ipsr),
    .exception_valid_o (exc_valid),
    .exception_num_o   (exc_num),
    .lockup_o          (lockup),
    .pending_o         (irq_waiting)
  );

  // ----------------------------------------------------------------------- bus
  logic        bus_start, bus_write, bus_fetch, byte_valid, bus_done;
  logic  [1:0] bus_size, byte_index;
  logic [31:0] bus_addr, bus_wdata;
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
        bus_start = !systick_hit;
        bus_write = dec.mem_write;
        bus_size  = dec.mem_size;
        bus_addr  = res;
      end
      S_MXFER: begin
        bus_start = slot_used;
        bus_write = !dec.multi_is_load;
      end
      S_EVEC, S_RPOP: bus_start = 1'b1;
      S_EPUSH: begin bus_start = 1'b1; bus_write = 1'b1; end
      default: ;
    endcase
  end

  // the last two words of a frame are not registers
  logic [31:0] xpsr_frame;
  assign xpsr_frame = {apsr, 3'b0, tbit, 14'b0, realign, 3'b0, ipsr};
  always_comb begin
    bus_wdata = rdata;
    if (state == S_EPUSH && idx[2:0] == 3'd6) bus_wdata = pc_full;
    if (state == S_EPUSH && idx[2:0] == 3'd7) bus_wdata = xpsr_frame;
  end

  mc_pin_bus u_bus (
    .clock       (clock),
    .reset_n     (reset_n),
    .start_i     (bus_start),
    .write_i     (bus_write),
    .fetch_i     (bus_fetch),
    .size_i      (bus_size),
    .addr_i      (bus_addr),
    .wdata_i     (bus_wdata),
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
  logic is_exc_return, instr_fault, writes_register;
  // BX to 0xFxxxxxxx in Handler mode returns from the exception
  assign is_exc_return = (dec.branch == BR_REG) && !dec.link && handler_mode &&
                         (opa[31:28] == 4'hF);
  assign instr_fault   = !dec.valid || misaligned;
  // (no system instruction accesses memory: leave the alignment check out)
  assign exec_ok       = (state == S_EXEC) && !dec.halt && dec.valid;
  assign writes_register = (dec.reg_we && dec.rd != 4'hf) || msr_msp || msr_psp;

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      state       <= S_CLEAR;
      idx         <= 5'd0;
      apsr        <= '0;
      pc          <= '0;
      res         <= '0;
      opa         <= '0;
      tbit        <= 1'b1;
      spsel       <= 1'b0;
      event_q     <= 1'b0;
      svc_q       <= 1'b0;
      num         <= 6'd0;
      realign     <= 1'b0;
      ret_pending <= 1'b0;
      ret_ok      <= 1'b0;
      ret_psp     <= 1'b0;
      systick_hit <= 1'b0;
    end else begin
      if (byte_valid && state != S_FETCH && state != S_FETCH2) res <= load_value;

      case (state)
        S_CLEAR: begin
          idx <= idx + 5'd1;
          if (idx == 5'd15) state <= S_VSP;
        end

        S_VSP: if (bus_done) state <= S_VSPW;
        S_VSPW: begin opa <= alu_y; state <= S_VPC; end
        S_VPC: if (bus_done) state <= S_VPCJ;
        S_VPCJ: begin
          pc    <= res[31:1];
          tbit  <= res[0];
          state <= S_NEXT;
        end

        S_NEXT: begin                              // between two instructions
          if (exc_accept) begin
            num   <= exc_num;
            opa   <= {24'b0, exc_num, 2'b00};
            state <= S_EVEC;
          end else if (!tbit) begin
            svc_q <= 1'b0;
            state <= S_TRAP;
          end else begin
            state <= S_FETCH;
          end
        end

        S_FETCH: if (bus_done) begin
          // 11101, 11110 and 11111 start a 32-bit instruction
          if (rx[7:5] == 3'b111 && rx[4:3] != 2'b00) state <= S_FETCH2;
          else                                        state <= S_DECODE;
        end
        S_FETCH2: if (bus_done) state <= S_DECODE;

        S_DECODE: state <= S_READ;              // dec <= dec_now

        S_READ: begin
          // r15 as an operand reads PC + 4, word aligned for ADR and LDR literal
          if (is_branch_imm || (!dec.multi && dec.ra == 4'hf))
            opa <= {pc_plus[31:2], pc_plus[1] & ~dec.pc_align, 1'b0};
          else
            opa <= rdata;
          if (dec.valid && dec.multi) state <= S_MSTART;
          else                        state <= S_READB;
        end

        S_READB: state <= S_EXEC;               // opb <= register B

        // A load or store moves the PC on when it completes, so that a fault
        // still has its address; everything else moves it here.
        S_EXEC: begin
          if (dec.halt) begin
            state <= S_HALT;
          end else if (instr_fault) begin
            svc_q <= 1'b0;
            state <= S_TRAP;
          end else begin
            res <= dec.link ? (next_instr | 32'd1)
                 : (dec.sys_op == SYS_MRS) ? mrs_data
                 : (msr_msp || msr_psp) ? sr_sp_wdata
                 : alu_y;
            if (sr_flags_we) apsr <= apsr_t'(sr_flags_wdata);
            else apsr <= apsr_t'((alu_flags & dec.flags_mask) | (apsr & ~dec.flags_mask));
            if (sr_spsel_we) spsel <= sr_spsel_wdata;
            systick_hit <= (alu_y[31:4] == 28'hE000_E01);

            if (is_exc_return) begin
              ret_ok  <= exc_return_ok(opa);
              ret_psp <= opa[2];
            end else if (dec.mem_read || dec.mem_write) begin
              // later
            end else if (dec.branch == BR_REG) begin
              pc   <= opa[31:1];
              tbit <= opa[0];
            end else if (dec.branch == BR_IMM)                 pc <= alu_y[31:1];
            else if (dec.branch == BR_COND && cond_met)        pc <= alu_y[31:1];
            else if (!is_branch && dec.reg_we && dec.rd == 4'hf)
                                                               pc <= alu_y[31:1];
            else                                               pc <= next_instr[31:1];

            if (is_exc_return)                       state <= S_RSTART;
            else if (dec.sys_op == SYS_SVC) begin
              svc_q <= 1'b1;
              state <= S_TRAP;
            end
            else if (dec.mem_read || dec.mem_write)  state <= S_MEM;
            else if (dec.alu == A_MUL) begin
              res   <= '0;
              apsr  <= apsr;
              idx   <= 5'd0;
              state <= S_MUL;
            end
            else if (dec.sys_op == SYS_WFI)          state <= S_SLEEP;
            else if (dec.sys_op == SYS_WFE) begin
              if (event_q) begin event_q <= 1'b0; state <= S_NEXT; end
              else         state <= S_SLEEP;
            end
            else if (dec.sys_op == SYS_SEV) begin
              event_q <= 1'b1;
              state   <= S_NEXT;
            end
            else if (writes_register)                state <= S_WB;
            else                                     state <= S_NEXT;
          end
        end

        S_MUL: begin
          res <= alu_y;
          opa <= {opa[30:0], 1'b0};
          idx <= idx + 5'd1;
          if (idx == 5'd31) begin
            apsr  <= apsr_t'((alu_flags & dec.flags_mask) | (apsr & ~dec.flags_mask));
            state <= S_WB;
          end
        end

        // WFI and WFE: until an interrupt is waiting, even a masked one
        S_SLEEP: if (irq_waiting) state <= S_NEXT;

        S_MEM: begin
          if (systick_hit) begin
            pc <= next_instr[31:1];
            if (dec.mem_read) begin res <= systick_rdata; state <= S_WB; end
            else              state <= S_NEXT;
          end else if (bus_done) begin
            pc <= next_instr[31:1];
            if (dec.mem_read) state <= S_WB;
            else              state <= S_NEXT;
          end
        end

        S_WB: state <= S_NEXT;

        S_MSTART: begin
          idx         <= 5'd0;
          ret_pending <= 1'b0;
          if (opa[1:0] != 2'b00) begin
            svc_q <= 1'b0;
            state <= S_TRAP;
          end else begin
            if (dec.multi_is_push) opa <= alu_y;
            state <= S_MXFER;
          end
        end

        S_MXFER: begin
          if (idx == 5'd9)     state <= S_MEND;
          else if (!slot_used) idx <= idx + 5'd1;
          else if (bus_done) begin
            if (dec.multi_is_load) state <= S_MWB;
            else                   state <= S_MINC;
          end
        end
        S_MWB: begin
          if (cur_reg == 4'hf) begin
            if (handler_mode && res[31:28] == 4'hF) begin
              ret_pending <= 1'b1;              // return once SP is written
              ret_ok      <= exc_return_ok(res);
              ret_psp     <= res[2];
            end else begin
              pc   <= res[31:1];
              tbit <= res[0];
            end
          end
          state <= S_MINC;
        end
        S_MINC: begin
          opa   <= alu_y;
          idx   <= idx + 5'd1;
          state <= S_MXFER;
        end
        // The base is written last, so that a fault leaves it unchanged. PUSH
        // ends where it started, so it subtracts again. LDM with its base in
        // the list keeps the load.
        S_MEND: begin
          if (!pops_pc) pc <= next_instr[31:1];
          res <= dec.multi_is_push ? alu_y : opa;
          if (dec.multi_is_load && base_in_list) state <= S_NEXT;
          else                                   state <= S_MBASE;
        end
        S_MBASE: if (ret_pending) state <= S_RSTART;
                 else             state <= S_NEXT;

        // ------------------------------------------------- exceptions
        S_TRAP: begin
          if (exc_accept) begin
            num   <= exc_num;
            opa   <= {24'b0, exc_num, 2'b00};
            state <= S_EVEC;
          end else begin
            state <= S_HALT;                    // lockup
          end
        end

        S_EVEC: if (bus_done) state <= S_ESAVE;
        S_ESAVE: begin opa <= rdata; state <= S_EFRAME; end   // ir <= vector
        S_EFRAME: begin
          opa     <= {alu_y[31:3], 3'b000};
          realign <= opa[2];
          idx     <= 5'd0;
          state   <= S_EPUSH;
        end
        S_EPUSH: if (bus_done) state <= S_EINC;
        S_EINC: begin
          opa   <= alu_y;
          idx   <= idx + 5'd1;
          if (idx == 5'd7) state <= S_ESUB;
          else             state <= S_EPUSH;
        end
        S_ESUB: begin res <= alu_y; state <= S_ESP; end
        S_ESP: begin                            // write SP, prepare EXC_RETURN
          res   <= handler_mode ? 32'hFFFF_FFF1 : use_psp ? 32'hFFFF_FFFD : 32'hFFFF_FFF9;
          state <= S_ELR;
        end
        S_ELR: state <= S_EJMP;
        S_EJMP: begin                           // IPSR changes here too
          pc      <= ir[31:1];
          tbit    <= ir[0];
          spsel   <= 1'b0;
          event_q <= 1'b1;
          state   <= S_NEXT;
        end

        S_RSTART: begin
          ret_pending <= 1'b0;
          opa         <= rdata;
          idx         <= 5'd0;
          if (ret_ok) state <= S_RPOP;
          else begin
            svc_q <= 1'b0;
            state <= S_TRAP;
          end
        end
        S_RPOP: if (bus_done) state <= S_RWB;
        S_RWB: state <= S_RINC;                 // word 6, the PC, goes to ir
        S_RINC: begin
          opa   <= alu_y;
          idx   <= idx + 5'd1;
          if (idx == 5'd7) state <= S_RFIN;
          else             state <= S_RPOP;
        end
        S_RFIN: begin                           // res holds the stacked xPSR
          res     <= alu_y;                     // the new SP
          apsr    <= apsr_t'(res[31:28]);
          tbit    <= res[24];
          spsel   <= ret_psp;
          pc      <= ir[31:1];
          event_q <= 1'b1;
          state   <= S_RSP;
        end
        S_RSP: state <= S_NEXT;

        S_HALT: ;
        default: state <= S_HALT;
      endcase

      // A bus error faults the instruction. While entering an exception it
      // becomes a HardFault, or stops the core if that was HardFault already.
      if (bus_error) begin
        svc_q <= 1'b0;
        if (state == S_VSP || state == S_VPC || (entry_failed && num == 6'd3))
          state <= S_HALT;
        else
          state <= S_TRAP;
      end
      if (lockup) state <= S_HALT;
    end
  end

  // read one register at a time, and not in the same clock as the ALU uses it
  always_ff @(posedge clock) if (state == S_READB) opb <= rdata;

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
    if (state == S_ESAVE || (state == S_RWB && idx == 5'd6)) ir <= res;
  end

  assign halt_o      = (state == S_HALT);
  assign executing_o = (state == S_EXEC) || (state == S_MSTART);
  assign pc_o        = pc_full;

endmodule : mc_core

`default_nettype wire
