`timescale 1ns / 1ps
`default_nettype none

///////////////////////////////////////////////////////////////////////
// DO NOT CHANGE THE MODULE INTERFACE
module cpu_core
  import ahb_pkg::*, cpu_pkg::*;
(
  input  logic clock,
  input  logic reset_n,

  output logic halt_o,
  output logic [31:0] pc_o,

  // AHB-Lite manager interface
  output logic [31:0] haddr_o,
  output logic  [1:0] htrans_o,
  output logic        hwrite_o,
  output logic  [2:0] hsize_o,
  output logic  [2:0] hburst_o,
  output logic  [3:0] hprot_o,
  output logic        hmastlock_o,
  output logic [31:0] hwdata_o,
  input  logic [31:0] hrdata_i,
  input  logic        hready_i,
  input  logic        hresp_i,

  // External interrupt requests: IRQ0-IRQ2
  input  logic  [2:0] irq_i
);
// DO NOT CHANGE THE MODULE INTERFACE
///////////////////////////////////////////////////////////////////////

///////////////////////////////////////////////////////////////////////
// MODULE IMPLEMENTATION (YOUR EDITS) BEGINS HERE

// ============================ IF ============================
logic [31:0] pc_IF, pc_2_IF, pc_4_IF;
logic [31:0] instruction_IF;
logic        instr_valid_IF;

logic        branch_taken_EX, branch_taken_ID;
logic        stall;       // load-use stall (hazard_unit)
logic        front_stall;  // hold fetch and IF/ID (pipeline_control)
logic        st2_hold;     // hold fetch and IF/ID for step 2 of a register-offset store
logic        id_ex_hold, ex_mem_hold, mem_wb_hold, mem_wb_bubble;
logic        fire_ex, flags_we, reg_we_en;
logic  [1:0] fwd_a, fwd_b;
logic [31:0] branch_target_EX, branch_target_ID;
logic        bu_taken, sync_redirect;
logic [31:0] bu_target;
logic        multi_in_mem, multi_redirect;   // multi-transfer unit (still used below)
logic [31:0] multi_redirect_pc;
logic        multi_running, multi_dep_ID;

logic        if_req_valid, if_req_ready;
logic [31:0] if_req_addr;
logic        if_rsp_valid, if_rsp_err;
logic [31:0] if_rsp_data;
logic        instr_fault_IF, fault_ID;
logic        data_rsp_err;
logic        multi_redirect_thumb;
logic        thumb_we, thumb_wdata;
logic        boot_msp_we;
logic [31:0] boot_msp_wdata;
logic        thumb_bit;    // EPSR.T, from fetch

// exception controller and unit (the instances are down by the bus)
logic        exc_valid, lockup;
logic  [5:0] exc_num;
logic        exc_entry_req, exc_exit_req;
logic [31:0] exc_ret_addr, exc_return;
logic        exc_busy, exc_redirect;
logic [31:0] exc_redirect_pc;
logic        exc_entry_start, exc_exit_done, exc_bad_return, exc_frame_err;
logic  [3:0] exc_rf_raddr, exc_rf_waddr;
logic        exc_rf_we;
logic [31:0] exc_rf_wdata;
logic        exc_msp_we, exc_psp_we, exc_spsel_we, exc_spsel_wdata, exc_xpsr_we;
logic [31:0] exc_sp_wdata, exc_xpsr_wdata;
logic        exc_mem_valid, exc_mem_write, exc_mem_ready, exc_mem_grant;
logic [31:0] exc_mem_addr, exc_mem_wdata;
logic        exc_mem_rsp_valid, exc_mem_rsp_err;
logic [31:0] exc_mem_rdata;

// exceptions are taken in EX (the logic is down in the Exceptions section)
logic        ex_svc, ex_fault, ex_bx_ret;   // what the instruction in EX is
logic        ex_kill;                       // it doesn't execute
logic        ex_wait;                       // it waits in EX for the older instructions
logic        ex_take;                       // its entry or return starts this cycle
logic        ex_hold;                       // keep the instruction in EX
logic        exc_hold;                      // keep IF and ID
logic        drained;                       // nothing older still uses memory
logic        drained_ret;
logic        drained_irq;                   // what an interrupt still waits for
logic        redir_pending;                 // EX is empty behind a taken branch: redir_pc runs next
logic [31:0] redir_pc;
logic        irq_mem_ok;
logic        sp_fwd_valid;                  // an older ALU write to SP not in the register file yet
logic [31:0] sp_fwd;
logic        svc_req, fault_req;
logic        pop_ret, pop_ret_now;          // a POP {pc} loaded an EXC_RETURN
logic [31:0] pop_ret_value;
logic        multi_jump;                    // a POP {pc} that is a normal jump
logic        ex_exc;                        // svc, fault or return in EX
logic        fault_pending;                 // a load/store faulted, waiting for its HardFault
logic [31:0] fault_pc;
logic        squash;                        // drop everything younger than the faulting load/store
logic        mem_squash;                    // the same, for the instruction in MEM
logic        irq_boundary;                  // an interrupt may replace the instruction in EX
logic        late_fault;                    // bad exc_return or frame bus error
logic [31:0] late_fault_pc;
logic [31:0] last_pc;
logic [31:0] pop_ret_pc;
logic        last_was_entry;
logic  [5:0] last_num;
logic        entry_undo;
logic        pipe_halt;

fetch u_fetch (
  .clock        (clock),
  .reset_n      (reset_n),
  .stall            (front_stall || st2_hold || exc_hold),
  .branch_target_EX (exc_redirect ? exc_redirect_pc :
                     multi_jump   ? multi_redirect_pc : branch_target_EX & 32'hFFFF_FFFE),
  .branch_taken_EX  (exc_redirect || branch_taken_EX || multi_jump),
  .branch_target_ID (branch_target_ID),
  .branch_taken_ID  (branch_taken_ID),
  .instr_bytes  (3'd2),
  .if_req_valid (if_req_valid),
  .if_req_addr  (if_req_addr),
  .if_req_ready (if_req_ready),
  .if_rsp_valid (if_rsp_valid),
  .if_rsp_data  (if_rsp_data),
  .if_rsp_err   (if_rsp_err),
  .thumb_we     (thumb_we),
  .thumb_wdata  (thumb_wdata),
  .instruction  (instruction_IF),
  .instr_valid  (instr_valid_IF),
  .instr_fault  (instr_fault_IF),
  .pc           (pc_IF),
  .pc_2         (pc_2_IF),
  .pc_4         (pc_4_IF),
  .boot_msp_we    (boot_msp_we),
  .boot_msp_wdata (boot_msp_wdata),
  .thumb_o        (thumb_bit)
);

// ========================== IF/ID ===========================
logic [31:0] pc_ID, pc_2_ID, pc_4_ID;
logic [31:0] instruction_ID;
logic        valid_ID;

if_id_reg u_if_id_reg (
  .clock          (clock),
  .reset_n        (reset_n),
  .flush          (exc_redirect || ex_take || squash || branch_taken_EX || multi_redirect || branch_taken_ID),  // exception, redirect from EX, multi or ID
  .stall          (front_stall || st2_hold || exc_hold),
  .pc_IF          (pc_IF),
  .pc_2_IF        (pc_2_IF),
  .pc_4_IF        (pc_4_IF),
  .instruction_IF (instruction_IF),
  .valid_IF       (instr_valid_IF),
  .fault_IF       (instr_fault_IF),
  .pc_ID          (pc_ID),
  .pc_2_ID        (pc_2_ID),
  .pc_4_ID        (pc_4_ID),
  .instruction_ID (instruction_ID),
  .valid_ID       (valid_ID),
  .fault_ID       (fault_ID)
);

// ============================ ID ============================
decode_t     dec_decoded, dec_raw, dec_ID;
logic [31:0] read_a_data, read_b_data;
logic [31:0] regfile_a_data, regfile_b_data;
logic  [3:0] ncvz;
logic  [3:0] apsr_next;

decoder u_decoder (
  .instr (instruction_ID),
  .dec   (dec_decoded)
);

// A failed fetch (bus error or Thumb bit clear) replaces the instruction with a fault.
always_comb begin
  dec_raw = dec_decoded;
  if (fault_ID) begin
    dec_raw         = '0;
    dec_raw.illegal = 1'b1;
    dec_raw.bytes   = 3'd2;
    dec_raw.fault   = 1'b1;
  end
end

// two-step register-offset stores: step 1 computes Rn + Rm, step 2 stores Rt there
logic st2_second;

assign st2_hold = valid_ID && dec_raw.st2 && !st2_second;

always_comb begin
  dec_ID = dec_raw;
  if (dec_raw.st2) begin
    if (!st2_second) begin
      dec_ID.mem_write = 1'b0;
    end else begin
      dec_ID.rb     = dec_raw.rt;
      dec_ID.use_ra = 1'b0;
      dec_ID.b_imm  = 1'b1;
      dec_ID.imm    = 32'b0;
    end
  end
end

always_ff @(posedge clock) begin
  if (!reset_n || exc_redirect || ex_take || branch_taken_EX || multi_redirect)
    st2_second <= 1'b0;
  else if (valid_ID && dec_raw.st2 && !front_stall && !exc_hold)
    st2_second <= !st2_second;
end

// B and BL redirect fetch from ID (uses the final dec_ID above)
id_branch_unit u_id_branch_unit (
  .valid_ID         (valid_ID),
  .dec_ID           (dec_ID),
  .pc_ID            (pc_ID),
  .front_stall      (front_stall || exc_hold),
  .branch_taken_EX  (exc_redirect || ex_take || branch_taken_EX || multi_redirect),
  .branch_taken_ID  (branch_taken_ID),
  .branch_target_ID (branch_target_ID)
);

logic [31:0] wb_data;
logic        spsel, handler_mode, primask;
logic [31:0] msp, psp, mrs_data, xpsr_frame;
logic  [5:0] ipsr;
logic        sr_msp_we, sr_psp_we, sr_spsel_we, sr_spsel_wdata, sr_flags_we;
logic [31:0] sr_sp_wdata;
logic  [3:0] sr_flags_wdata;
logic  [3:0] rd_wb;
logic        reg_we_wb;
logic        multi_rf_we;
logic  [3:0] multi_rf_rd, multi_store_reg;
logic [31:0] multi_rf_data;

// port B reads the store data during a multi-transfer (ID is stalled then)
register_file reg_file (
  .clk               (clock),
  .rst_n             (reset_n),
  .ra                (dec_ID.ra),
  .rb                (exc_busy ? exc_rf_raddr : multi_running ? multi_store_reg : dec_ID.rb),
  .rd                (exc_rf_we ? exc_rf_waddr : multi_rf_we ? multi_rf_rd : rd_wb),
  .reg_we            (exc_rf_we || reg_we_wb || multi_rf_we),
  .write_data        (exc_rf_we ? exc_rf_wdata : multi_rf_we ? multi_rf_data : wb_data),
  .read_a_data       (regfile_a_data),
  .read_b_data       (regfile_b_data),
  .apsr_flag_update  (exc_xpsr_we ? exc_xpsr_wdata[31:28] : apsr_next),
  .apsr_flag_we      (exc_xpsr_we || (flags_we && !ex_kill)),
  .apsr_flag_current (ncvz),
  .spsel_o           (spsel),
  .handler_mode_i    (handler_mode),
  .msp_we            (exc_msp_we || sr_msp_we || boot_msp_we),
  .msp_wdata         (exc_msp_we ? exc_sp_wdata : boot_msp_we ? boot_msp_wdata : sr_sp_wdata),
  .psp_we            (exc_psp_we || sr_psp_we),
  .psp_wdata         (exc_psp_we ? exc_sp_wdata : sr_sp_wdata),
  .spsel_we          (exc_spsel_we || sr_spsel_we),
  .spsel_wdata       (exc_spsel_we ? exc_spsel_wdata : sr_spsel_wdata),
  .msp_o             (msp),
  .psp_o             (psp),
  .sp_o              (),
  .sp_is_psp_o       ()
);

// register 15 reads as PC + 4, rounded down to a word for ADR and LDR literal
assign read_a_data = (dec_ID.ra == 4'hf) ? (pc_4_ID & (dec_ID.pc_align ? ~32'd3 : ~32'd0))
                                         : regfile_a_data;
assign read_b_data = (dec_ID.rb == 4'hf) ? pc_4_ID : regfile_b_data;

// ========================== ID/EX ===========================
id_ex_t id_ex;
logic [31:0] a_EX, b_EX;   // EX operands after forwarding (driven in EX)

// On id_ex_hold the instruction in EX stays, but it reloads itself with its
// forwarded operands: WB can get a bubble while EX waits, and the value
// forwarded from WB would be lost.
id_ex_reg u_id_ex_reg (
  .clock         (clock),
  .reset_n       (reset_n),
  // nothing gets into EX while an exception is on its way
  .flush         (exc_busy || ex_take || pop_ret || squash || lockup || branch_taken_EX || multi_redirect),
  .valid_i       (ex_hold ? id_ex.valid : (valid_ID && !front_stall)),
  .pc_i          (ex_hold ? id_ex.pc    : pc_ID),
  .dec_i         (ex_hold ? id_ex.dec   : dec_ID),
  .read_a_data_i (ex_hold ? a_EX        : read_a_data),
  .read_b_data_i (ex_hold ? b_EX        : read_b_data),  .hold         (1'b0),
  .id_ex_o       (id_ex)
);

// ============================ EX ============================
ex_mem_t ex_mem_next, ex_mem;
logic        reg_we_EX, b_sel, load_signed;
logic  [3:0] set_flags;
logic  [1:0] wb_sel, mem_we_size, size;
dec_alu_e    alu_op_i;

control u_control (
  .ctrl        (id_ex.dec),
  .reg_we      (reg_we_EX),
  .b_sel       (b_sel),
  .set_flags   (set_flags),
  .alu_op_i    (alu_op_i),
  .mem_we_size (mem_we_size),
  .size        (size),
  .load_signed (load_signed),
  .wb_sel      (wb_sel)
);

logic [31:0] op_b, alu_result, ex_result;
apsr_t       alu_flags;

always_comb begin
  case (fwd_a)
    2'b01:   a_EX = ex_mem.result;
    2'b10:   a_EX = wb_data;
    default: a_EX = id_ex.read_a_data;
  endcase
  case (fwd_b)
    2'b01:   b_EX = ex_mem.result;
    2'b10:   b_EX = wb_data;
    default: b_EX = id_ex.read_b_data;
  endcase
end

assign op_b = b_sel ? id_ex.dec.imm : b_EX;

// two-step stores: step 1 saves Rn + Rm, step 2 uses it as the address
logic        st2_step1_EX, st2_step2_EX;
logic [31:0] st2_addr, alu_a;

assign st2_step1_EX = id_ex.valid && id_ex.dec.st2 && !id_ex.dec.mem_write;
assign st2_step2_EX = id_ex.valid && id_ex.dec.st2 &&  id_ex.dec.mem_write;

always_ff @(posedge clock) begin
  if (st2_step1_EX) st2_addr <= alu_result;
end

assign alu_a = st2_step2_EX ? st2_addr : a_EX;

alu u_alu (
  .alu_op_i (dec_to_alu(alu_op_i)),
  .a_i      (alu_a),
  .b_i      (op_b),
  .apsr_i   (apsr_t'(ncvz)),
  .result_o (alu_result),
  .apsr_o   (alu_flags)
);

assign apsr_next = sr_flags_we ? sr_flags_wdata : ((ncvz & ~set_flags) | (alu_flags & set_flags));

special_regs u_special_regs (
  .clock          (clock),
  .reset_n        (reset_n),
  .exec_i         (id_ex.valid && reset_n && fire_ex && !ex_kill),
  .sys_op_i       (id_ex.dec.sys_op),
  .sysm_i         (id_ex.dec.sysm),
  .cps_im_i       (id_ex.dec.imm[0]),
  .msr_data_i     (a_EX),
  .flags_i        (ncvz),
  .msp_i          (msp),
  .psp_i          (psp),
  .spsel_i        (spsel),
  .ipsr_we_i      (exc_xpsr_we),
  .ipsr_wdata_i   (exc_xpsr_wdata[5:0]),
  .primask_o      (primask),
  .ipsr_o         (ipsr),
  .handler_mode_o (handler_mode),
  .xpsr_frame_o   (xpsr_frame),
  .mrs_data_o     (mrs_data),
  .msp_we_o       (sr_msp_we),
  .psp_we_o       (sr_psp_we),
  .sp_wdata_o     (sr_sp_wdata),
  .spsel_we_o     (sr_spsel_we),
  .spsel_wdata_o  (sr_spsel_wdata),
  .flags_we_o     (sr_flags_we),
  .flags_wdata_o  (sr_flags_wdata),
  .sync_o         (sync_redirect)
);

logic [31:0] branch_link_value;

branch_unit u_branch_unit (
  .valid_EX      (id_ex.valid),
  .fire_EX       (reset_n && fire_ex && !ex_kill),
  .ctrl          (id_ex.dec),
  .apsr          (apsr_t'(ncvz)),
  .pc_EX         (id_ex.pc),
  .reg_target_EX (a_EX),
  .alu_result_EX (alu_result),
  .branch_taken  (bu_taken),
  .branch_target (bu_target),
  .link_value_EX (branch_link_value)
);

assign branch_taken_EX  = bu_taken | sync_redirect;

// BX, BLX and POP {pc} set the Thumb bit from bit 0 of their target
// an exception entry or return sets it from the xPSR it writes
assign thumb_we    = exc_xpsr_we || multi_jump || (branch_taken_EX && id_ex.dec.branch == BR_REG);
assign thumb_wdata = exc_xpsr_we ? exc_xpsr_wdata[24] :
                     multi_jump  ? multi_redirect_thumb : a_EX[0];
assign branch_target_EX = sync_redirect ? (id_ex.pc + 32'd4) : bu_target;

// a multi-transfer passes its base value (forwarded) to MEM
assign ex_result = id_ex.dec.link  ? branch_link_value
                 : id_ex.dec.multi ? a_EX
                 : (id_ex.dec.sys_op == SYS_MRS) ? mrs_data
                 :                   alu_result;

assign pc_o   = id_ex.valid ? id_ex.pc : 32'hFFFF_FFFF;

// ========================== EX/MEM ==========================
logic data_access;

assign ex_mem_next.pc         = id_ex.pc;
assign ex_mem_next.result     = ex_result;
assign ex_mem_next.store_data = b_EX;
// an instruction replaced by an exception goes on as a bubble
assign ex_mem_next.mem_ctl    = (ex_kill || !fire_ex) ? 5'b0 : {mem_we_size, size, load_signed};
assign ex_mem_next.wb_ctl     = (ex_kill || !fire_ex) ? 7'b0 : {id_ex.dec.rd, reg_we_EX, 1'b0, wb_sel[0] & ~wb_sel[1]};

assign ex_mem_next.multi          = id_ex.dec.multi && !ex_kill && fire_ex;
assign ex_mem_next.multi_is_load  = id_ex.dec.multi_is_load;
assign ex_mem_next.multi_is_push  = id_ex.dec.multi_is_push;
assign ex_mem_next.multi_is_stack = id_ex.dec.multi_is_stack;
assign ex_mem_next.multi_base_reg = id_ex.dec.multi_base_reg;
assign ex_mem_next.multi_reg_list = id_ex.dec.multi_reg_list;

ex_mem_reg u_ex_mem_reg (
  .clock       (clock),
  .reset_n     (reset_n),
  .ex_mem_i    (ex_mem_next),
  .hold        (ex_mem_hold),
  .ex_mem_o    (ex_mem),
  .data_access (data_access)
);

hazard_unit u_hazard_unit (
  .ra_ID     (dec_ID.ra),
  .rb_ID     (dec_ID.rb),
  .use_ra_ID (dec_ID.use_ra),
  .use_rb_ID (dec_ID.use_rb),
  .rd_EX     (id_ex.dec.rd),
  .we_EX     (reg_we_EX),
  .rd_MEM    (ex_mem.wb_ctl[6:3]),
  .we_MEM    (ex_mem.wb_ctl[2]),
  .rd_WB     (rd_wb),
  .we_WB     (reg_we_wb),
  .stall     (stall),
  .ra_EX     (id_ex.dec.ra),
  .rb_EX     (id_ex.dec.rb),
  .load_EX   (id_ex.dec.mem_read),
  .sp_access_ID (valid_ID && (dec_ID.sys_op == SYS_MRS || dec_ID.sys_op == SYS_MSR)),
  .fwd_a     (fwd_a),
  .fwd_b     (fwd_b)
);

// ============================ MEM ===========================
///////////////////////LSU///////////////////////
// Pipeline ↔ LSU
logic        lsu_req_valid, lsu_req_ready;
logic        lsu_req_write, lsu_req_signed;
logic [31:0] lsu_req_addr, lsu_req_wdata;
logic  [1:0] lsu_req_size;

logic        lsu_rsp_valid, lsu_rsp_ready, lsu_rsp_err;
logic        multi_fault;
// Peter: qualify these with rsp_valid / multi_done, and retain the MEM PC
// until completion. A store response must participate in exception retirement.
logic        lsu_fault;
logic [31:0] lsu_fault_pc;
logic [31:0] lsu_rsp_rdata;
logic        lsu_busy;
logic        lsu_bus_busy;   // only what's really on the bus, for the exception port

logic        multi_ready, multi_done, multi_base_writeback, multi_instr_done;
logic [31:0] multi_new_base, multi_load_data;
logic  [3:0] multi_load_reg;
logic        multi_load_valid, multi_load_ready;

assign lsu_fault = (lsu_rsp_valid && lsu_rsp_err) || (multi_done && multi_fault);

// Metadata belongs to the accepted instruction, not whichever instruction
// happens to occupy EX/MEM when a delayed bus ERROR arrives.
always_ff @(posedge clock) begin
  if (!reset_n) lsu_fault_pc <= 0;
  else if ((lsu_req_valid && lsu_req_ready) || (multi_in_mem && multi_ready))
    lsu_fault_pc <= ex_mem.pc;
end

assign multi_in_mem  = ex_mem.multi && !mem_squash;   // a younger push/pop behind a fault never starts
assign multi_running = multi_in_mem && !multi_instr_done;

// ID waits behind a multi-transfer in EX only if it reads a register the transfer writes
logic [15:0] multi_writes;

assign multi_writes = (id_ex.dec.multi_is_load ? id_ex.dec.multi_reg_list : 16'b0)
                    | (16'b1 << id_ex.dec.multi_base_reg);
// MRS reads MSP/PSP in EX, so it also waits behind a multi-transfer that moves SP
assign multi_dep_ID = id_ex.dec.multi &&
                      ((dec_ID.use_ra && multi_writes[dec_ID.ra]) ||
                       (dec_ID.use_rb && multi_writes[dec_ID.rb]) ||
                       (dec_ID.sys_op == SYS_MRS && multi_writes[13]) ||
                       multi_writes[15]);

// LSU ↔ future AHB manager
logic        data_req_valid, data_req_ready;
logic        data_req_write;
logic [31:0] data_req_addr, data_req_wdata;
logic  [1:0] data_req_size;
logic        data_rsp_valid;
logic [31:0] data_rsp_data;

load_store_unit #(.ENABLE_MULTI(1'b1)) u_lsu (
  .clock          (clock),
  .reset_n        (reset_n),

  .req_valid      (lsu_req_valid),
  .req_ready      (lsu_req_ready),
  .req_write      (lsu_req_write),
  .req_addr       (lsu_req_addr),
  .req_wdata      (lsu_req_wdata),
  .req_size       (lsu_req_size),
  .req_signed     (lsu_req_signed),

  .rsp_valid      (lsu_rsp_valid),
  .rsp_ready      (lsu_rsp_ready),
  .rsp_rdata      (lsu_rsp_rdata),
  .rsp_err        (lsu_rsp_err),
  .busy           (lsu_busy),
  .bus_busy       (lsu_bus_busy),

  .data_req_valid (data_req_valid),
  .data_req_ready (data_req_ready),
  .data_req_addr  (data_req_addr),
  .data_req_write (data_req_write),
  .data_req_size  (data_req_size),
  .data_req_wdata (data_req_wdata),
  .data_rsp_valid (data_rsp_valid),
  .data_rsp_data  (data_rsp_data),
  .data_rsp_err   (data_rsp_err),

  .multi_valid          (multi_in_mem),
  .multi_is_load        (ex_mem.multi_is_load),
  .multi_is_push        (ex_mem.multi_is_push),
  .multi_is_stack       (ex_mem.multi_is_stack),
  .multi_base_reg       (ex_mem.multi_base_reg),
  .multi_base_addr      (ex_mem.result),
  .multi_reg_list       (ex_mem.multi_reg_list),
  .multi_ready          (multi_ready),
  .multi_done           (multi_done),
  .multi_fault          (multi_fault),
  .multi_base_writeback (multi_base_writeback),
  .multi_new_base       (multi_new_base),
  .multi_store_reg      (multi_store_reg),
  .multi_load_reg       (multi_load_reg),
  .multi_store_data     (regfile_b_data),
  .multi_load_valid     (multi_load_valid),
  .multi_load_ready     (multi_load_ready),
  .multi_load_data      (multi_load_data)
);
///////////////////////LSU///////////////////////

assign lsu_req_write  = (ex_mem.mem_ctl[4:3] == MemWrite);
assign lsu_req_addr   = ex_mem.result;
assign lsu_req_wdata  = ex_mem.store_data;
assign lsu_req_size   = ex_mem.mem_ctl[2:1];
assign lsu_req_signed = ex_mem.mem_ctl[0];


///////////////////////Systick///////////////////////
logic        systick_hit, systick_sel;
logic [31:0] systick_rdata;
logic        systick_irq;

// Misaligned PPB accesses must take the LSU fault path too; otherwise the
// internal SysTick bypass would silently perform an invalid access.
assign systick_hit = data_access && (ex_mem.result[31:4] == 28'hE000_E01) &&
                     ((lsu_req_size == 2'b00) ||
                      (lsu_req_size == 2'b01 && !lsu_req_addr[0]) ||
                      (lsu_req_size == 2'b10 && lsu_req_addr[1:0] == 0));
assign systick_sel = systick_hit && !ex_mem_hold && !mem_squash;

systick u_systick (
  .clk   (clock),
  .rst_n (reset_n),
  .sel   (systick_sel),
  .write (lsu_req_write),
  .addr  (ex_mem.result[3:2]),
  .wdata (ex_mem.store_data),
  .rdata (systick_rdata),
  .tick_irq (systick_irq)
);


// ===================== Pipeline control =====================
// A load or store sends its request from MEM. A load waits for its data in WB;
// a store does not wait for its data phase (nothing reads a store's answer),
// so it moves through WB at once. The LSU still finishes the store: it stays
// busy until the data phase ends, so the next memory request and the halt wait.
mem_wb_t mem_wb_next, mem_wb;
logic    wb_memop;       // a load in WB, waiting for its data
logic    pc_rsp_ready;   // pipeline_control: the load in WB takes the LSU's answer
logic    lsu_last_is_store;

// a store to an unmapped address faults late, so it waits in WB like a load
logic wb_store_faults;
assign wb_store_faults = (mem_wb.mem_ctl[4:3] == MemWrite) &&
                         !(mem_wb.result[31:30] == 2'b00 ||
                           mem_wb.result[31:12] == 20'h4000_1 ||
                           mem_wb.result[31:12] == 20'h4000_2);

assign wb_memop = (mem_wb.mem_ctl[4:3] == MemRead) || wb_store_faults;

// The LSU raises a response for a store too; nobody needs it, so take it right away.
// Only one request is outstanding, so the last one accepted tells which this is.
always_ff @(posedge clock) begin
  if (!reset_n)
    lsu_last_is_store <= 1'b0;
  else if (lsu_req_valid && lsu_req_ready)
    lsu_last_is_store <= lsu_req_write;
end

assign lsu_rsp_ready = pc_rsp_ready || lsu_last_is_store;

pipeline_control u_pipeline_control (
  .mem_memop     (data_access && !systick_hit && !mem_squash),
  .wb_memop      (wb_memop),
  .halt_in_ex    (id_ex.valid & id_ex.dec.halt),
  .ld_use_stall  (stall),
  .lsu_req_ready (lsu_req_ready),
  .lsu_rsp_valid (lsu_rsp_valid),
  .lsu_busy      (lsu_busy),
  .multi_stall   (multi_dep_ID),
  .multi_wait    (multi_running),
  .mem_addr      (ex_mem.result),
  .mem_size      (ex_mem.mem_ctl[2:1]),
  .mem_any_access(data_access),
  .wb_load       (mem_wb.mem_ctl[4:3] == MemRead),
  .wb_store_risky(wb_store_faults),
  .wb_addr       (mem_wb.result),
  .wb_size       (mem_wb.mem_ctl[2:1]),
  .irq_mem_ok    (irq_mem_ok),
  .front_stall   (front_stall),
  .id_ex_hold    (id_ex_hold),
  .ex_mem_hold   (ex_mem_hold),
  .mem_wb_hold   (mem_wb_hold),
  .mem_wb_bubble (mem_wb_bubble),
  .fire_ex       (fire_ex),
  .flags_we      (flags_we),
  .reg_we_en     (reg_we_en),
  .lsu_req_valid (lsu_req_valid),
  .lsu_rsp_ready (pc_rsp_ready),
  .halt_o        (pipe_halt)
);

// ========================== MEM/WB ==========================

// bubble into WB while MEM waits for the LSU to take its request
assign mem_wb_next.result = systick_hit ? systick_rdata : ex_mem.result;
assign mem_wb_next.rdata = '0;
assign mem_wb_next.mem_ctl = (mem_wb_bubble || systick_hit || mem_squash) ? '0 : ex_mem.mem_ctl;
assign mem_wb_next.wb_ctl = (mem_wb_bubble || mem_squash) ? '0 : systick_hit   ? {ex_mem.wb_ctl[6:2], 2'b00} : ex_mem.wb_ctl;

mem_wb_reg u_mem_wb_reg (
  .clock    (clock),
  .reset_n  (reset_n),
  .mem_wb_i (mem_wb_next),
  .hold     (mem_wb_hold),
  .mem_wb_o (mem_wb)
);

// ============================ WB ============================
assign rd_wb     = mem_wb.wb_ctl[6:3];
assign reg_we_wb = reset_n && reg_we_en && mem_wb.wb_ctl[2] &&
                   !(wb_memop && lsu_rsp_err) && !lsu_fault;   // no younger write in the fault cycle
assign wb_data   = (mem_wb.wb_ctl[1:0] == 2'b01) ? lsu_rsp_rdata : mem_wb.result;

logic multi_wb_ready, multi_wb_busy;

writeback u_multi_writeback (
  .clock                (clock),
  .reset_n              (reset_n),
  .enable_i             (1'b1),
  .multi_start_i        (multi_in_mem && multi_ready),
  .multi_base_reg_i     (ex_mem.multi_base_reg),
  .start_ready_o        (multi_wb_ready),
  .busy_o               (multi_wb_busy),
  .multi_load_valid     (multi_load_valid),
  .multi_load_ready     (multi_load_ready),
  .multi_load_reg       (multi_load_reg),
  .multi_load_data      (multi_load_data),
  .multi_done           (multi_done),
  .multi_base_writeback (multi_base_writeback),
  .multi_new_base       (multi_new_base),
  .rf_we_o              (multi_rf_we),
  .rf_rd_o              (multi_rf_rd),
  .rf_data_o            (multi_rf_data),
  .redirect_valid_o     (multi_redirect),
  .redirect_pc_o        (multi_redirect_pc),
  .redirect_thumb_o     (multi_redirect_thumb),
  .instr_done_o         (multi_instr_done)
);

// ======================== Exceptions ========================
// svc, an instruction that can't run, and a return (bx with an EXC_RETURN in
// handler mode) never execute. they wait in EX until nothing older uses memory,
// then the exception unit takes over and the instruction is dropped
assign ex_svc    = id_ex.valid && id_ex.dec.sys_op == SYS_SVC;
assign ex_fault  = id_ex.valid && id_ex.dec.fault;
assign ex_bx_ret = id_ex.valid && id_ex.dec.branch == BR_REG && !id_ex.dec.link &&
                   handler_mode && a_EX[31:28] == 4'hF;
assign ex_exc    = ex_svc || ex_fault || ex_bx_ret;
assign ex_kill   = ex_exc || squash || exc_entry_start;   // an interrupt drops a normal instruction too

// the exception unit reads SP when it starts, so an older SP write must be done too
// a return doesn't wait for an older store still on the bus (the exception port
// lets it finish first), only for one that faulted
assign drained_ret = !data_access && !wb_memop && !multi_in_mem && !multi_wb_busy && !squash &&
                 !(ex_mem.wb_ctl[2] && ex_mem.wb_ctl[6:3] == 4'd13) &&
                 !(mem_wb.wb_ctl[2] && mem_wb.wb_ctl[6:3] == 4'd13);
// an interrupt only waits for an older access that may fault; the others finish
// on the bus ahead of the exception. an ALU write to SP is forwarded instead
assign drained_irq = irq_mem_ok && !multi_in_mem && !multi_wb_busy && !squash &&
                     !(ex_mem.wb_ctl[2] && ex_mem.wb_ctl[6:3] == 4'd13 && ex_mem.wb_ctl[1:0] == 2'b01) &&
                     !(mem_wb.wb_ctl[2] && mem_wb.wb_ctl[6:3] == 4'd13 && mem_wb.wb_ctl[1:0] == 2'b01);

assign sp_fwd_valid = (ex_mem.wb_ctl[2] && ex_mem.wb_ctl[6:3] == 4'd13) || (reg_we_wb && rd_wb == 4'd13);
assign sp_fwd       = (ex_mem.wb_ctl[2] && ex_mem.wb_ctl[6:3] == 4'd13) ? {ex_mem.result[31:2], 2'b00}
                                                                       : {wb_data[31:2], 2'b00};

assign drained = !lsu_busy && !data_access && !wb_memop && !multi_in_mem && !multi_wb_busy &&
                 !(ex_mem.wb_ctl[2] && ex_mem.wb_ctl[6:3] == 4'd13) &&
                 !(mem_wb.wb_ctl[2] && mem_wb.wb_ctl[6:3] == 4'd13);

// a load/store fault shows up after the instruction has left EX. everything
// younger is dropped in that cycle, then the fault waits until the LSU is quiet
assign mem_squash = (lsu_rsp_valid && lsu_rsp_err) || fault_pending;
assign squash     = lsu_fault || fault_pending;

always_ff @(posedge clock) begin
  if (!reset_n || exc_entry_start)
    fault_pending <= 1'b0;
  else if (lsu_fault) begin
    fault_pending <= 1'b1;
    fault_pc      <= lsu_fault_pc;
  end
end

// a POP {pc} in handler mode that loads an EXC_RETURN is a return too. it only
// shows up when the pop is done, so remember it until the return can start
assign pop_ret_now = multi_redirect && handler_mode && multi_redirect_pc[31:28] == 4'hF;
assign multi_jump  = multi_redirect && !pop_ret_now;

always_ff @(posedge clock) begin
  if (!reset_n || ex_take)
    pop_ret <= 1'b0;
  else if (pop_ret_now) begin
    pop_ret       <= 1'b1;
    pop_ret_value <= {multi_redirect_pc[31:1], multi_redirect_thumb};
    pop_ret_pc    <= ex_mem.pc;
  end
end

// an interrupt can come in front of any normal instruction in EX once nothing
// older uses memory. that instruction runs after the handler returns
// a taken branch in EX leaves EX empty until its target arrives. an interrupt
// can come then too, in front of the target
always_ff @(posedge clock) begin
  if (!reset_n)
    redir_pending <= 1'b0;
  else if (branch_taken_EX && fire_ex && !ex_kill) begin
    redir_pending <= 1'b1;
    redir_pc      <= branch_target_EX & 32'hFFFF_FFFE;
  end else if (id_ex.valid || ex_take || exc_busy || exc_redirect || multi_redirect || squash)
    redir_pending <= 1'b0;
end

assign irq_boundary = (id_ex.valid ? (!id_ex.dec.halt && !ex_exc) : redir_pending) && !squash && !pop_ret &&
                      !late_fault && drained_irq && !exc_busy;

always_ff @(posedge clock) begin
  if (ex_take) begin
    last_was_entry <= exc_entry_start;
    last_num       <= exc_num;
    last_pc        <= exc_entry_start ? exc_ret_addr : pop_ret ? pop_ret_pc : id_ex.pc;
  end
end

// bad exc_return or a bus error on the frame becomes a hardfault
always_ff @(posedge clock) begin
  if (!reset_n || exc_entry_start)
    late_fault <= 1'b0;
  else if (exc_bad_return) begin
    late_fault    <= 1'b1;
    late_fault_pc <= pop_ret ? pop_ret_pc : id_ex.pc;
  end else if (exc_frame_err) begin
    late_fault    <= 1'b1;
    late_fault_pc <= last_pc;
  end
end

// failed entry, clear it in the controller again (a failed hardfault locks up instead)
assign entry_undo = exc_frame_err && last_was_entry && last_num != 6'd3;

assign svc_req   = ex_svc && drained && !exc_busy;
assign fault_req = (ex_fault || fault_pending || late_fault) && drained && !exc_busy;

assign exc_entry_req = exc_valid;
assign exc_ret_addr  = fault_pending ? fault_pc :              // back to the load/store
                       late_fault    ? late_fault_pc :
                       ex_svc        ? id_ex.pc + 32'd2 :      // svc returns past itself
                       id_ex.valid   ? id_ex.pc :
                                       redir_pc;                // an interrupt in the gap after a branch
assign exc_exit_req  = (ex_bx_ret || pop_ret) && drained_ret && !late_fault;
assign exc_return    = pop_ret ? pop_ret_value : a_EX;

// the instruction in EX is used up once its entry or return starts
assign ex_take  = exc_entry_start || (exc_exit_req && !exc_busy && !exc_bad_return);
assign ex_wait  = ex_exc && !ex_take && !squash;   // an older fault drops it instead
assign ex_hold  = id_ex_hold || ex_wait;
assign exc_hold = exc_busy || ex_wait || pop_ret || fault_pending || late_fault || lockup;

assign halt_o = pipe_halt || lockup;

// systick's irq depends on this cycle's access to it, which loops back through
// the LSU and the bus port, so it goes to the controller a cycle later
logic systick_irq_q;

always_ff @(posedge clock) begin
  if (!reset_n)
    systick_irq_q <= 1'b0;
  else
    systick_irq_q <= systick_irq;
end

// the controller picks which exception to take, the unit pushes and pops the frame
exception_controller u_exception_controller (
  .clock              (clock),
  .reset_n            (reset_n),
  .primask_i          (primask),
  .systick_i          (systick_irq_q),
  .irq_i              (irq_i),
  .fault_i            (fault_req),
  .svc_i              (svc_req),
  .irq_boundary_i     (irq_boundary),
  .entry_accept_i     (exc_entry_start),
  .return_commit_i    (exc_exit_done || entry_undo),
  .return_exception_i (entry_undo ? last_num : ipsr),   // still the old ipsr in the exit_done cycle
  .exception_valid_o  (exc_valid),
  .exception_num_o    (exc_num),
  .lockup_o           (lockup)
);

exception_unit u_exception_unit (
  .clock         (clock),
  .reset_n       (reset_n),
  .entry_req     (exc_entry_req),
  .exc_num       (exc_num),
  .ret_addr      (exc_ret_addr),
  .exit_req      (exc_exit_req),
  .exc_return    (exc_return),
  .msp           (msp),
  .psp           (psp),
  .sp_fwd_valid  (sp_fwd_valid),
  .sp_fwd        (sp_fwd),
  .spsel         (spsel),
  .xpsr          ({ncvz, 3'b0, thumb_bit, 18'b0, ipsr}),
  .rf_raddr      (exc_rf_raddr),
  .rf_rdata      (regfile_b_data),
  .rf_we         (exc_rf_we),
  .rf_waddr      (exc_rf_waddr),
  .rf_wdata      (exc_rf_wdata),
  .mem_valid     (exc_mem_valid),
  .mem_ready     (exc_mem_ready),
  .mem_write     (exc_mem_write),
  .mem_addr      (exc_mem_addr),
  .mem_wdata     (exc_mem_wdata),
  .mem_rsp_valid (exc_mem_rsp_valid),
  .mem_rsp_err   (exc_mem_rsp_err),
  .mem_rdata     (exc_mem_rdata),
  .msp_we        (exc_msp_we),
  .psp_we        (exc_psp_we),
  .sp_wdata      (exc_sp_wdata),
  .spsel_we      (exc_spsel_we),
  .spsel_wdata   (exc_spsel_wdata),
  .xpsr_we       (exc_xpsr_we),
  .xpsr_wdata    (exc_xpsr_wdata),
  .busy          (exc_busy),
  .redirect      (exc_redirect),
  .redirect_pc   (exc_redirect_pc),
  .entry_start   (exc_entry_start),
  .exit_done     (exc_exit_done),
  .bad_return    (exc_bad_return),
  .frame_err     (exc_frame_err)
);

// ============================ Bus ===========================
// one AHB-Lite manager for fetch and the LSU (a data request wins)
logic ahb_busy;

// the exception unit takes over the data port while it pushes or pops
logic bus_data_req_valid, bus_data_req_ready, bus_data_req_write;
logic [31:0] bus_data_req_addr, bus_data_req_wdata, bus_data_rsp_data;
logic [1:0] bus_data_req_size;
logic bus_data_rsp_valid, bus_data_rsp_err;
exception_mem_port u_exception_mem_port (
  .clock(clock), .reset_n(reset_n), .normal_busy(lsu_bus_busy || data_access),
  .normal_req_valid(data_req_valid), .normal_req_ready(data_req_ready),
  .normal_req_write(data_req_write), .normal_req_addr(data_req_addr),
  .normal_req_wdata(data_req_wdata), .normal_req_size(data_req_size),
  .normal_rsp_valid(data_rsp_valid), .normal_rsp_err(data_rsp_err),
  .normal_rsp_data(data_rsp_data),
  .exc_active(exc_entry_req || exc_exit_req || exc_busy), .exc_req_valid(exc_mem_valid),
  .exc_req_ready(exc_mem_ready), .exc_grant(exc_mem_grant),
  .exc_req_write(exc_mem_write), .exc_req_addr(exc_mem_addr), .exc_req_wdata(exc_mem_wdata),
  .exc_rsp_valid(exc_mem_rsp_valid), .exc_rsp_err(exc_mem_rsp_err), .exc_rsp_data(exc_mem_rdata),
  .data_req_valid(bus_data_req_valid), .data_req_ready(bus_data_req_ready),
  .data_req_write(bus_data_req_write), .data_req_addr(bus_data_req_addr),
  .data_req_wdata(bus_data_req_wdata), .data_req_size(bus_data_req_size),
  .data_rsp_valid(bus_data_rsp_valid), .data_rsp_err(bus_data_rsp_err),
  .data_rsp_data(bus_data_rsp_data)
);

ahb_manager u_ahb_manager (
  .clock          (clock),
  .reset_n        (reset_n),
  .if_req_valid   (if_req_valid),
  .if_req_ready   (if_req_ready),
  .if_req_addr    (if_req_addr),
  .if_rsp_valid   (if_rsp_valid),
  .if_rsp_data    (if_rsp_data),
  .if_rsp_err     (if_rsp_err),
  .data_req_valid (bus_data_req_valid),
  .data_req_ready (bus_data_req_ready),
  .data_req_addr  (bus_data_req_addr),
  .data_req_write (bus_data_req_write),
  .data_req_size  (bus_data_req_size),
  .data_req_wdata (bus_data_req_wdata),
  .data_rsp_valid (bus_data_rsp_valid),
  .data_rsp_data  (bus_data_rsp_data),
  .data_rsp_err   (bus_data_rsp_err),
  .busy           (ahb_busy),
  .haddr_o        (haddr_o),
  .htrans_o       (htrans_o),
  .hwrite_o       (hwrite_o),
  .hsize_o        (hsize_o),
  .hburst_o       (hburst_o),
  .hprot_o        (hprot_o),
  .hmastlock_o    (hmastlock_o),
  .hwdata_o       (hwdata_o),
  .hrdata_i       (hrdata_i),
  .hready_i       (hready_i),
  .hresp_i        (hresp_i)
);

/* verilator lint_off UNUSEDSIGNAL */
logic unused_inputs;
assign unused_inputs = &{lsu_fault, lsu_fault_pc, exc_mem_ready, exc_mem_grant, exc_mem_rsp_valid, exc_mem_rsp_err, exc_mem_rdata, ahb_busy, multi_wb_ready, multi_wb_busy};
/* verilator lint_on UNUSEDSIGNAL */

endmodule : cpu_core
