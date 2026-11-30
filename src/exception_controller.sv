`timescale 1ns / 1ps
`default_nettype none

module exception_controller (
  input  logic        clock,
  input  logic        reset_n,
  input  logic        primask_i,
  input  logic        systick_i,
  input  logic [2:0]  irq_i,

  // Peter supplies synchronous events from the oldest valid instruction
  // or the exception sequencer. Keep the event valid until accepted.
  input  logic        fault_i,
  input  logic        svc_i,
  input  logic        irq_boundary_i,

  // Accept on entry start, using exception_num_o on that edge.
  // Report a return only after the frame has been restored successfully.
  input  logic        entry_accept_i,
  input  logic        return_commit_i,
  input  logic [5:0]  return_exception_i,

  output logic        exception_valid_o,
  output logic [5:0]  exception_num_o,
  output logic        lockup_o,
  output logic        pending_o   // an interrupt is waiting (wakes WFI and WFE)
);
  localparam logic [5:0] HARDFAULT = 6'd3;
  localparam logic [5:0] SVC       = 6'd11;
  localparam logic [5:0] SYSTICK   = 6'd15;
  localparam logic [5:0] IRQ0      = 6'd16;
  localparam logic [5:0] IRQ1      = 6'd17;
  localparam logic [5:0] IRQ2      = 6'd18;

  logic hardfault_active_q, svc_active_q;
  // In vector order: SysTick, IRQ0, IRQ1, IRQ2.
  logic [3:0] irq_active_q, pending_q, irq_previous_q;
  logic [3:0] irq_lines, irq_pending, irq_accept, irq_return;
  logic configurable_allowed, hardfault_request;
  logic lockup_q, lockup_request;

  assign irq_lines = {irq_i, systick_i};
  // A rising edge can pend even while active. A held level repends
  // once its handler is inactive. Bypass the register for immediate arbitration.
  assign irq_pending = pending_q | (irq_lines & (~irq_active_q | ~irq_previous_q));

  // All configurable exceptions have priority 0 and cannot preempt each other.
  assign configurable_allowed = !primask_i && !hardfault_active_q &&
                                !svc_active_q && !(|irq_active_q);
  assign hardfault_request = fault_i || (svc_i && !configurable_allowed);
  assign lockup_request = hardfault_request && hardfault_active_q;
  assign lockup_o = reset_n && (lockup_q || lockup_request);

  assign pending_o = |irq_pending;

  always_comb begin
    exception_valid_o = 1'b0;
    exception_num_o = 6'd0;
    if (reset_n && !lockup_o) begin
      if (hardfault_request) begin
        exception_valid_o = 1'b1;
        exception_num_o = HARDFAULT;
      end else if (svc_i) begin
        exception_valid_o = 1'b1;
        exception_num_o = SVC;
      end else if (configurable_allowed && irq_boundary_i && (|irq_pending)) begin
        exception_valid_o = 1'b1;
        // Equal priorities are resolved by lowest exception number.
        if (irq_pending[0])      exception_num_o = SYSTICK;
        else if (irq_pending[1]) exception_num_o = IRQ0;
        else if (irq_pending[2]) exception_num_o = IRQ1;
        else                     exception_num_o = IRQ2;
      end
    end
  end

  assign irq_accept = {
    exception_num_o == IRQ2, exception_num_o == IRQ1,
    exception_num_o == IRQ0, exception_num_o == SYSTICK
  } & {4{entry_accept_i && exception_valid_o}};
  assign irq_return = {
    return_exception_i == IRQ2, return_exception_i == IRQ1,
    return_exception_i == IRQ0, return_exception_i == SYSTICK
  } & {4{return_commit_i}};

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      hardfault_active_q <= 1'b0;
      svc_active_q <= 1'b0;
      irq_active_q <= '0;
      pending_q <= '0;
      irq_previous_q <= '0;
      lockup_q <= 1'b0;
    end else begin
      lockup_q <= lockup_q || lockup_request;
      irq_previous_q <= irq_lines;
      pending_q <= irq_pending & ~irq_accept;
      irq_active_q <= (irq_active_q & ~irq_return) | irq_accept;

      if (entry_accept_i && exception_valid_o && exception_num_o == HARDFAULT)
        hardfault_active_q <= 1'b1;
      else if (return_commit_i && return_exception_i == HARDFAULT)
        hardfault_active_q <= 1'b0;

      if (entry_accept_i && exception_valid_o && exception_num_o == SVC)
        svc_active_q <= 1'b1;
      else if (return_commit_i && return_exception_i == SVC)
        svc_active_q <= 1'b0;
    end
  end
endmodule

`default_nettype wire
