`timescale 1ns / 1ps
`default_nettype none

// System Control Block (ARMv6-M B3.2.2):
//   0xE000_ED04  ICSR  (Interrupt Control and State Register, B3.2.4)
//   0xE000_ED08  VTOR  (Vector Table Offset Register, B3.2.5)
module scb (
  input  logic        clock,
  input  logic        reset_n,

  input  logic        sel,
  input  logic        write,
  input  logic        is_vtor,      // 0: ICSR (0xE000_ED04), 1: VTOR (0xE000_ED08)
  input  logic [31:0] wdata,
  output logic [31:0] rdata,

  // Exception state inputs for ICSR reads
  input  logic        pendsv_pending_i,
  input  logic        systick_pending_i,
  input  logic        isr_pending_i,
  input  logic  [5:0] vect_pending_i,
  input  logic  [5:0] vect_active_i,

  // Write strobes from ICSR writes
  output logic        pendsv_set_o,
  output logic        pendsv_clr_o,
  output logic        pendst_set_o,
  output logic        pendst_clr_o,

  // Vector table base offset (VTOR.TBLOFF, bits [31:7])
  output logic [31:7] vtor_tbloff_o
);

  logic [31:7] tbloff_q;
  logic        icsr_write;
  logic        vtor_write;

  assign icsr_write = sel && write && !is_vtor;
  assign vtor_write = sel && write &&  is_vtor;

  // VTOR: all of TBLOFF ([31:7]) is writable and resets to 0; [6:0] are RES0.
  always_ff @(posedge clock) begin
    if (!reset_n) begin
      tbloff_q <= '0;
    end else if (vtor_write) begin
      tbloff_q <= wdata[31:7];
    end
  end

  assign vtor_tbloff_o = tbloff_q;

  // ICSR write-1-to-set / write-1-to-clear strobes (no NMI on this core, so bit 31 is WI).
  assign pendsv_set_o = icsr_write && wdata[28];
  assign pendsv_clr_o = icsr_write && wdata[27];
  assign pendst_set_o = icsr_write && wdata[26];
  assign pendst_clr_o = icsr_write && wdata[25];

  logic [31:0] icsr_rdata;
  logic [31:0] vtor_rdata;

  assign icsr_rdata = {
    1'b0,               // [31]    NMIPENDSET: RAZ/WI (no NMI)
    2'b00,              // [30:29] Reserved: RAZ
    pendsv_pending_i,   // [28]    PENDSVSET: reads PendSV pending state
    1'b0,               // [27]    PENDSVCLR: WO, reads as 0
    systick_pending_i,  // [26]    PENDSTSET: reads SysTick pending state
    1'b0,               // [25]    PENDSTCLR: WO, reads as 0
    1'b0,               // [24]    Reserved: RAZ
    1'b0,               // [23]    ISRPREEMPT: debug-only, 0 in normal execution
    isr_pending_i,      // [22]    ISRPENDING: external NVIC IRQ (IRQ0-2) pending
    1'b0,               // [21]    Reserved: RAZ
    3'b000,             // [20:18] VECTPENDING[8:6]
    vect_pending_i,     // [17:12] VECTPENDING[5:0] (ignores PRIMASK)
    3'b000,             // [11:9]  Reserved in ARMv6-M: RAZ
    3'b000,             // [8:6]   VECTACTIVE[8:6]
    vect_active_i       // [5:0]   VECTACTIVE[5:0]
  };

  assign vtor_rdata = {tbloff_q, 7'b0};

  assign rdata = is_vtor ? vtor_rdata : icsr_rdata;

  /* verilator lint_off UNUSEDSIGNAL */
  logic unused_wdata;
  assign unused_wdata = &{1'b0, wdata[6:0]};
  /* verilator lint_on UNUSEDSIGNAL */

endmodule : scb

`default_nettype wire
