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

  // SCB ICSR pending control and status
  input  logic        pendsv_set_i,
  input  logic        pendsv_clr_i,
  input  logic        pendst_set_i,
  input  logic        pendst_clr_i,
  output logic        pendsv_pending_o,
  output logic        systick_pending_o,
  output logic        isr_pending_o,
  output logic [5:0]  vect_pending_o,

  output logic        exception_valid_o,
  output logic [5:0]  exception_num_o,
  output logic        lockup_o
);
  localparam logic [5:0] HARDFAULT = 6'd3;
  localparam logic [5:0] SVC       = 6'd11;
  localparam logic [5:0] PENDSV    = 6'd14;
  localparam logic [5:0] SYSTICK   = 6'd15;
  localparam logic [5:0] IRQ0      = 6'd16;
  localparam logic [5:0] IRQ1      = 6'd17;
  localparam logic [5:0] IRQ2      = 6'd18;

  logic hardfault_active_q, svc_active_q;
  logic pendsv_active_q, pendsv_pending_q, pendsv_accept;
  // In vector order: SysTick, IRQ0, IRQ1, IRQ2.
  logic [3:0] irq_active_q, pending_q, irq_previous_q;
  logic [3:0] irq_lines, irq_pending, irq_accept, irq_return;
  logic configurable_allowed, hardfault_request;
  logic lockup_q, lockup_request;

  assign irq_lines = {irq_i, systick_i};
  // A rising edge can pend even while active. A held level repends
  // once its handler is inactive. Bypass the register for immediate arbitration.
  assign irq_pending = pending_q | (irq_lines & (~irq_active_q | ~irq_previous_q));

  // Highest-priority pending enabled exception (ARMv6-M B3.2.4: ignores PRIMASK and active state).
  // Equal priorities (all 0) are resolved by lowest exception number.
  always_comb begin
    if (pendsv_pending_q)       vect_pending_o = PENDSV;
    else if (irq_pending[0])    vect_pending_o = SYSTICK;
    else if (irq_pending[1])    vect_pending_o = IRQ0;
    else if (irq_pending[2])    vect_pending_o = IRQ1;
    else if (irq_pending[3])    vect_pending_o = IRQ2;
    else                        vect_pending_o = 6'd0;
  end

  assign pendsv_pending_o  = pendsv_pending_q;
  assign systick_pending_o = irq_pending[0];
  assign isr_pending_o     = |irq_pending[3:1];

  // All configurable exceptions have priority 0 and cannot preempt each other.
  assign configurable_allowed = !primask_i && !hardfault_active_q &&
                                !svc_active_q && !pendsv_active_q && !(|irq_active_q);
  assign hardfault_request = fault_i || (svc_i && !configurable_allowed);
  assign lockup_request = hardfault_request && hardfault_active_q;
  assign lockup_o = reset_n && (lockup_q || lockup_request);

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
      end else if (configurable_allowed && irq_boundary_i && (vect_pending_o != 6'd0)) begin
        exception_valid_o = 1'b1;
        exception_num_o = vect_pending_o;
      end
    end
  end

  assign pendsv_accept = entry_accept_i && exception_valid_o && (exception_num_o == PENDSV);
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
      pendsv_active_q <= 1'b0;
      pendsv_pending_q <= 1'b0;
      irq_active_q <= '0;
      pending_q <= '0;
      irq_previous_q <= '0;
      lockup_q <= 1'b0;
    end else begin
      lockup_q <= lockup_q || lockup_request;
      irq_previous_q <= irq_lines;

      if (pendst_set_i)
        pending_q[0] <= 1'b1;
      else if (pendst_clr_i)
        pending_q[0] <= 1'b0;
      else
        pending_q[0] <= irq_pending[0] & ~irq_accept[0];

      pending_q[3:1] <= irq_pending[3:1] & ~irq_accept[3:1];
      irq_active_q <= (irq_active_q & ~irq_return) | irq_accept;

      if (pendsv_set_i)
        pendsv_pending_q <= 1'b1;
      else if (pendsv_clr_i || pendsv_accept)
        pendsv_pending_q <= 1'b0;

      if (pendsv_accept)
        pendsv_active_q <= 1'b1;
      else if (return_commit_i && return_exception_i == PENDSV)
        pendsv_active_q <= 1'b0;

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
