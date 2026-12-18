`default_nettype none

// What `just fmax` builds for the FPGA: the whole system, top_level, just as
// your programs run on it: your cpu_core on the AHB-Lite bus, with the
// interconnect, ahb_mem (Code and SRAM, in the FPGA's block RAM), the APB
// bridge, the LEDs, and your cycle_counter. So the estimate counts the paths
// between your core and the bus, as well as those inside your core: e.g. a
// load's data from the memory (hrdata) through your core to a register, or
// your registers to the address phase (haddr, htrans, ...) and into the
// memory and the bridge.
//
// The memory takes in the address phase at the rising edge, as every
// register does (synthesis puts that address register inside the block
// RAM), so the whole design is on one clock and every path gets the whole
// period: e.g. from your address phase into the block RAM, or from the
// block RAM's read data through the interconnect into your core. WK4's and
// WK5's memory worked on the falling edge instead, so paths into and out of
// it got half the period each; fmax.py still handles that (MEM_PHASE), but
// nothing here uses the falling edge, so it never comes up.
//
// The core's pc, pc2 and halt, and the LEDs, are folded into one output pin, so
// synthesis can't remove any of the system. Code holds made-up words
// (scripts/fmax.py writes them, and top_level passes them on to ahb_mem),
// not a program: timing doesn't depend on what the program is.
module fmax_top #(
  parameter string CODE_INIT_FILE = ""
) (
  input  wire  clock,
  input  wire  reset_in,
  output logic watch
);

  logic reset_n;
  always_ff @(posedge clock) reset_n <= !reset_in;

  logic        halt;
  logic [31:0] pc;
  logic [31:0] pc2;
  logic  [5:0] leds;

  top_level #(.CODE_INIT_FILE(CODE_INIT_FILE)) system (
    .clock  (clock),
    .reset_n(reset_n),
    .halt   (halt),
    .pc     (pc),
    .pc2    (pc2),
    .leds   (leds)
  );

  always_ff @(posedge clock) watch <= ^{halt, pc, pc2, leds};

endmodule : fmax_top
