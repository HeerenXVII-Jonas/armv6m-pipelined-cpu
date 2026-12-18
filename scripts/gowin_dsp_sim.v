// Simulation models of the Gowin GW2A DSP cells, for gate-level simulation
// (`just test-programs-synth`).
//
// yosys's gowin/cells_sim.v has no models for these (oss-cad-suite 2026-06-14 and 2026-10-12),
// only port lists in cells_xtra_gw*.v, which aren't simulation models. Without them, a netlist
// with a DSP cell doesn't compile. The justfile's _build-synth appends this file to its copy of
// cells_sim.v, unless that copy already has a MULT9X9.
//
// synth_gowin (gowin/dsp_map.v) turns a `*` into a plain combinational MULT9X9, MULT18X18 or
// MULT36X36: every register parameter left at 0, CLK, CE and RESET tied to 0, ASEL/BSEL 0. The
// other cells, and the registers, are modelled too.
//
// Everything here follows Gowin's DSP User Guide, UG287 (version 1.3.3E), cited by section,
// figure and table. A parameter value the guide doesn't define, or that these models don't
// cover, stops the simulation with an error naming the cell instance and the parameter.
//
// Shared behaviour (UG287 chapter 3 and the parameter tables of chapter 4):
// - Each register parameter (AREG, PIPE_REG, OUT_REG, ...) is 0 for "bypass mode" (no register:
//   the value passes straight through) or 1 for "registered mode".
// - All of a cell's registers share its CLK, CE (clock enable, active high) and RESET (active
//   high). RESET clears a register to 0 whatever CE is. The *_RESET_MODE parameter says whether
//   the reset is "SYNC" (at the next rising CLK edge) or "ASYNC" (at once). The registers start
//   at 0, as they do on the FPGA after configuration.
// - ASIGN/BSIGN (and DSIGN) say whether an operand is signed (two's complement) or unsigned.
//   Multiplier outputs are exact products.
// - The ALU cells (MULTALU*, MULTADDALU18X18, ALU54D) add in 55 bits (Figure 3-1: the ALU and
//   CASO are 55 bits wide); DOUT is the low 54 bits. "ACC" is the cell's own output register
//   (REGOUT) fed back, so accumulating needs OUT_REG = 1. ACCLOAD = 1 adds ACC, ACCLOAD = 0
//   adds 0 instead ("reload 0").


// ---------------------------------------------------------------------------------------------
// Helpers, used by every cell below.

// One optional register (UG287 Table 3-2). USED = 0 is bypass mode (Q = D), USED = 1 is
// registered mode (Q = the register). R is always the register itself, for the accumulators.
module gowin_dsp_reg #(parameter WIDTH = 1, parameter USED = 0, parameter RESET_MODE = "SYNC",
                       parameter NAME = "")
                      (input CLK, input CE, input RESET, input [WIDTH-1:0] D,
                       output [WIDTH-1:0] Q, output [WIDTH-1:0] R);
  reg [WIDTH-1:0] r = {WIDTH{1'b0}};

  initial begin
    if (USED !== 0 && USED !== 1)
      $fatal(1, "gowin_dsp_sim.v: %m: %0s = %0d is not modelled (it must be 0 or 1)", NAME, USED);
    if (RESET_MODE != "SYNC" && RESET_MODE != "ASYNC")
      $fatal(1, "gowin_dsp_sim.v: %m: reset mode \"%0s\" is not modelled (it must be \"SYNC\" or \"ASYNC\")",
             RESET_MODE);
  end

  generate
    if (RESET_MODE == "ASYNC") begin : async_reset
      always @(posedge CLK or posedge RESET)
        if (RESET) r <= {WIDTH{1'b0}};
        else if (CE) r <= D;
    end else begin : sync_reset
      always @(posedge CLK)
        if (RESET) r <= {WIDTH{1'b0}};
        else if (CE) r <= D;
    end
  endgenerate

  assign Q = USED ? r : D;
  assign R = r;
endmodule

// Widens operand X to OUT bits: as a two's complement number if SIGNED is 1, as an unsigned
// number if it is 0 (ASIGN, BSIGN, DSIGN: "sign bit input signal", UG287 Tables 4-1 to 4-13).
// This is the only place any cell here looks at a sign input.
module gowin_dsp_extend #(parameter IN = 9, parameter OUT = 18)
                         (input [IN-1:0] X, input SIGNED, output [OUT-1:0] Y);
  assign Y = {{(OUT-IN){SIGNED & X[IN-1]}}, X};
endmodule

// The multiplier of MULT9X9, MULT18X18 and MULT36X36 (UG287 4.2, Figures 4-3, 4-5, 4-7):
// input registers on A, B and their signs, the multiplier, the pipeline register REGP, then the
// output register REGOUT. SOA is A after its input register, through the SOA register REGSD;
// SOB is B after its input register.
module gowin_dsp_mult #(parameter N = 9, parameter AREG = 0, parameter BREG = 0,
                        parameter ASIGN_REG = 0, parameter BSIGN_REG = 0, parameter PIPE_REG = 0,
                        parameter OUT_REG = 0, parameter SOA_REG = 0,
                        parameter RESET_MODE = "SYNC", parameter OUT_REG_NAME = "OUT_REG")
                       (input CLK, input CE, input RESET, input [N-1:0] A, input [N-1:0] B,
                        input ASIGN, input BSIGN,
                        output [2*N-1:0] DOUT, output [N-1:0] SOA, output [N-1:0] SOB);
  wire [N-1:0]   a, b;
  wire           asign, bsign;
  wire [2*N-1:0] a_ext, b_ext, product, piped;

  gowin_dsp_reg #(N, AREG,      RESET_MODE, "AREG")      rega (CLK, CE, RESET, A, a, );
  gowin_dsp_reg #(N, BREG,      RESET_MODE, "BREG")      regb (CLK, CE, RESET, B, b, );
  gowin_dsp_reg #(1, ASIGN_REG, RESET_MODE, "ASIGN_REG") rega_sign (CLK, CE, RESET, ASIGN, asign, );
  gowin_dsp_reg #(1, BSIGN_REG, RESET_MODE, "BSIGN_REG") regb_sign (CLK, CE, RESET, BSIGN, bsign, );

  gowin_dsp_extend #(N, 2*N) exta (a, asign, a_ext);
  gowin_dsp_extend #(N, 2*N) extb (b, bsign, b_ext);
  assign product = a_ext * b_ext;

  gowin_dsp_reg #(2*N, PIPE_REG, RESET_MODE, "PIPE_REG")   regp   (CLK, CE, RESET, product, piped, );
  gowin_dsp_reg #(2*N, OUT_REG,  RESET_MODE, OUT_REG_NAME) regout (CLK, CE, RESET, piped, DOUT, );
  gowin_dsp_reg #(N,   SOA_REG,  RESET_MODE, "SOA_REG")    regsd  (CLK, CE, RESET, a, SOA, );
  assign SOB = b;
endmodule


// ---------------------------------------------------------------------------------------------
// Multipliers (UG287 4.2): DOUT = A * B. ASEL/BSEL pick each operand from A/B (0) or from the
// shift input SIA/SIB (1), which comes from the previous DSP's SOA/SOB.

module MULT9X9(A, SIA, B, SIB, ASIGN, BSIGN, ASEL, BSEL, CE, CLK, RESET, DOUT, SOA, SOB);
  input  [8:0]  A, SIA;
  input  [8:0]  B, SIB;
  input         ASIGN, BSIGN;
  input         ASEL, BSEL;
  input         CE;
  input         CLK;
  input         RESET;
  output [17:0] DOUT;
  output [8:0]  SOA, SOB;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter OUT_REG = 1'b0;
  parameter PIPE_REG = 1'b0;
  parameter ASIGN_REG = 1'b0;
  parameter BSIGN_REG = 1'b0;
  parameter SOA_REG = 1'b0;
  parameter MULT_RESET_MODE = "SYNC";

  gowin_dsp_mult #(9, AREG, BREG, ASIGN_REG, BSIGN_REG, PIPE_REG, OUT_REG, SOA_REG, MULT_RESET_MODE)
    mult (CLK, CE, RESET, ASEL ? SIA : A, BSEL ? SIB : B, ASIGN, BSIGN, DOUT, SOA, SOB);
endmodule

module MULT18X18(A, SIA, B, SIB, ASIGN, BSIGN, ASEL, BSEL, CE, CLK, RESET, DOUT, SOA, SOB);
  input  [17:0] A, SIA;
  input  [17:0] B, SIB;
  input         ASIGN, BSIGN;
  input         ASEL, BSEL;
  input         CE;
  input         CLK;
  input         RESET;
  output [35:0] DOUT;
  output [17:0] SOA, SOB;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter OUT_REG = 1'b0;
  parameter PIPE_REG = 1'b0;
  parameter ASIGN_REG = 1'b0;
  parameter BSIGN_REG = 1'b0;
  parameter SOA_REG = 1'b0;
  parameter MULT_RESET_MODE = "SYNC";

  gowin_dsp_mult #(18, AREG, BREG, ASIGN_REG, BSIGN_REG, PIPE_REG, OUT_REG, SOA_REG, MULT_RESET_MODE)
    mult (CLK, CE, RESET, ASEL ? SIA : A, BSEL ? SIB : B, ASIGN, BSIGN, DOUT, SOA, SOB);
endmodule

// MULT36X36 has two output registers, OUT0_REG and OUT1_REG (Table 4-8), but UG287 doesn't say
// which bits of DOUT each one holds (Figure 4-7 draws only one, REGOUT0). So the model only
// accepts the two set the same way: both 0 (no output register) or both 1 (one register on all
// 72 bits of DOUT). Setting them differently stops the simulation.
module MULT36X36(A, B, ASIGN, BSIGN, CE, CLK, RESET, DOUT);
  input  [35:0] A;
  input  [35:0] B;
  input         ASIGN, BSIGN;
  input         CE;
  input         CLK;
  input         RESET;
  output [71:0] DOUT;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter OUT0_REG = 1'b0;
  parameter OUT1_REG = 1'b0;
  parameter PIPE_REG = 1'b0;
  parameter ASIGN_REG = 1'b0;
  parameter BSIGN_REG = 1'b0;
  parameter MULT_RESET_MODE = "SYNC";

  initial if (OUT0_REG != OUT1_REG)
    $fatal(1, "gowin_dsp_sim.v: %m: MULT36X36 with OUT0_REG = %0d and OUT1_REG = %0d is not modelled (they must be equal)",
           OUT0_REG, OUT1_REG);

  wire [35:0] unused_soa, unused_sob;
  gowin_dsp_mult #(36, AREG, BREG, ASIGN_REG, BSIGN_REG, PIPE_REG, OUT0_REG, 0, MULT_RESET_MODE, "OUT0_REG")
    mult (CLK, CE, RESET, A, B, ASIGN, BSIGN, DOUT, unused_soa, unused_sob);
endmodule


// ---------------------------------------------------------------------------------------------
// Multipliers with an ALU (UG287 4.3, 4.4). Registers in order: the input registers (A, B, C, D,
// the signs, and ACCLOAD's first register ACCLOAD_REG0), the multiplier, the pipeline registers
// (PIPE_REG on the product, and ACCLOAD_REG1), the ALU, then the output register (OUT_REG).
// B_ADD_SUB and C_ADD_SUB (0: add, 1: subtract) pick the +/- in the mode tables.

// MULTALU18X18 (4.3.2, Table 4-12): MULTALU18X18_MODE
//   0: DOUT = ACC/0 +/- A*B +/- C      (B_ADD_SUB on A*B, C_ADD_SUB on C)
//   1: DOUT = ACC/0 +/- A*B + CASI     (B_ADD_SUB on A*B)
//   2: DOUT = A*B +/- D + CASI         (B_ADD_SUB on D)
module MULTALU18X18(A, B, CLK, CE, RESET, ASIGN, BSIGN, ACCLOAD, DSIGN, C, D, CASI, DOUT, CASO);
  input  [17:0] A, B;
  input         CLK, CE, RESET;
  input         ASIGN, BSIGN;
  input         ACCLOAD, DSIGN;
  input  [53:0] C, D;
  input  [54:0] CASI;
  output [53:0] DOUT;
  output [54:0] CASO;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter CREG = 1'b0;
  parameter DREG = 1'b0;
  parameter DSIGN_REG = 1'b0;
  parameter ASIGN_REG = 1'b0;
  parameter BSIGN_REG = 1'b0;
  parameter ACCLOAD_REG0 = 1'b0;
  parameter ACCLOAD_REG1 = 1'b0;
  parameter MULT_RESET_MODE = "SYNC";
  parameter PIPE_REG = 1'b0;
  parameter OUT_REG = 1'b0;
  parameter B_ADD_SUB = 1'b0;
  parameter C_ADD_SUB = 1'b0;
  parameter MULTALU18X18_MODE = 0;

  localparam MODE = MULTALU18X18_MODE;
  initial begin
    if (MODE > 2)
      $fatal(1, "gowin_dsp_sim.v: %m: MULTALU18X18_MODE = %0d is not modelled (0, 1 or 2)", MODE);
    if (B_ADD_SUB > 1)
      $fatal(1, "gowin_dsp_sim.v: %m: B_ADD_SUB = %0d is not modelled (0 or 1)", B_ADD_SUB);
    if (C_ADD_SUB > 1 || (C_ADD_SUB && MODE != 0))
      $fatal(1, "gowin_dsp_sim.v: %m: C_ADD_SUB = %0d is not modelled in mode %0d (only mode 0 has C)", C_ADD_SUB, MODE);
  end

  wire [17:0] a, b;
  wire [53:0] c, d;
  wire        asign, bsign, dsign, accload_1, accload;
  wire [54:0] a_ext, b_ext, product, p, c_ext, d_ext, acc, alu;

  gowin_dsp_reg #(18, AREG,         MULT_RESET_MODE, "AREG")         rega (CLK, CE, RESET, A, a, );
  gowin_dsp_reg #(18, BREG,         MULT_RESET_MODE, "BREG")         regb (CLK, CE, RESET, B, b, );
  gowin_dsp_reg #(54, CREG,         MULT_RESET_MODE, "CREG")         regc (CLK, CE, RESET, C, c, );
  gowin_dsp_reg #(54, DREG,         MULT_RESET_MODE, "DREG")         regd (CLK, CE, RESET, D, d, );
  gowin_dsp_reg #(1,  ASIGN_REG,    MULT_RESET_MODE, "ASIGN_REG")    rega_sign (CLK, CE, RESET, ASIGN, asign, );
  gowin_dsp_reg #(1,  BSIGN_REG,    MULT_RESET_MODE, "BSIGN_REG")    regb_sign (CLK, CE, RESET, BSIGN, bsign, );
  gowin_dsp_reg #(1,  DSIGN_REG,    MULT_RESET_MODE, "DSIGN_REG")    regd_sign (CLK, CE, RESET, DSIGN, dsign, );
  gowin_dsp_reg #(1,  ACCLOAD_REG0, MULT_RESET_MODE, "ACCLOAD_REG0") regacc0 (CLK, CE, RESET, ACCLOAD, accload_1, );

  gowin_dsp_extend #(18, 55) exta (a, asign, a_ext);
  gowin_dsp_extend #(18, 55) extb (b, bsign, b_ext);
  gowin_dsp_extend #(54, 55) extc (c, 1'b1, c_ext);
  gowin_dsp_extend #(54, 55) extd (d, dsign, d_ext);
  assign product = a_ext * b_ext;

  gowin_dsp_reg #(55, PIPE_REG,     MULT_RESET_MODE, "PIPE_REG")     regp (CLK, CE, RESET, product, p, );
  gowin_dsp_reg #(1,  ACCLOAD_REG1, MULT_RESET_MODE, "ACCLOAD_REG1") regacc1 (CLK, CE, RESET, accload_1, accload, );

  wire [54:0] acc_or_0 = accload ? acc : 55'd0;
  wire [54:0] p_signed = B_ADD_SUB ? -p : p;
  assign alu = MODE == 0 ? acc_or_0 + p_signed + (C_ADD_SUB ? -c_ext : c_ext) :
               MODE == 1 ? acc_or_0 + p_signed + CASI :
                           p + (B_ADD_SUB ? -d_ext : d_ext) + CASI;

  gowin_dsp_reg #(55, OUT_REG, MULT_RESET_MODE, "OUT_REG") regout (CLK, CE, RESET, alu, CASO, acc);
  assign DOUT = CASO[53:0];

  always @(accload) if (accload === 1'b1 && MODE != 2 && !OUT_REG)
    $fatal(1, "gowin_dsp_sim.v: %m: MULTALU18X18 accumulating (ACCLOAD = 1) with OUT_REG = 0 is not modelled");
endmodule

// MULTALU36X18 (4.3.1, Table 4-10): MULTALU36X18_MODE
//   0: DOUT = A*B +/- C                (C_ADD_SUB on C)
//   1: DOUT = ACC/0 + A*B
//   2: DOUT = A*B + CASI
module MULTALU36X18(A, B, C, ASIGN, BSIGN, ACCLOAD, CE, CLK, RESET, CASI, DOUT, CASO);
  input  [17:0] A;
  input  [35:0] B;
  input  [53:0] C;
  input         ASIGN, BSIGN, ACCLOAD;
  input         CE;
  input         CLK;
  input         RESET;
  input  [54:0] CASI;
  output [53:0] DOUT;
  output [54:0] CASO;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter CREG = 1'b0;
  parameter OUT_REG = 1'b0;
  parameter PIPE_REG = 1'b0;
  parameter ASIGN_REG = 1'b0;
  parameter BSIGN_REG = 1'b0;
  parameter ACCLOAD_REG0 = 1'b0;
  parameter ACCLOAD_REG1 = 1'b0;
  parameter MULT_RESET_MODE = "SYNC";
  parameter MULTALU36X18_MODE = 0;
  parameter C_ADD_SUB = 1'b0;

  localparam MODE = MULTALU36X18_MODE;
  initial begin
    if (MODE > 2)
      $fatal(1, "gowin_dsp_sim.v: %m: MULTALU36X18_MODE = %0d is not modelled (0, 1 or 2)", MODE);
    if (C_ADD_SUB > 1 || (C_ADD_SUB && MODE != 0))
      $fatal(1, "gowin_dsp_sim.v: %m: C_ADD_SUB = %0d is not modelled in mode %0d (only mode 0 has C)", C_ADD_SUB, MODE);
  end

  wire [17:0] a;
  wire [35:0] b;
  wire [53:0] c;
  wire        asign, bsign, accload_1, accload;
  wire [54:0] a_ext, b_ext, product, p, c_ext, acc, alu;

  gowin_dsp_reg #(18, AREG,         MULT_RESET_MODE, "AREG")         rega (CLK, CE, RESET, A, a, );
  gowin_dsp_reg #(36, BREG,         MULT_RESET_MODE, "BREG")         regb (CLK, CE, RESET, B, b, );
  gowin_dsp_reg #(54, CREG,         MULT_RESET_MODE, "CREG")         regc (CLK, CE, RESET, C, c, );
  gowin_dsp_reg #(1,  ASIGN_REG,    MULT_RESET_MODE, "ASIGN_REG")    rega_sign (CLK, CE, RESET, ASIGN, asign, );
  gowin_dsp_reg #(1,  BSIGN_REG,    MULT_RESET_MODE, "BSIGN_REG")    regb_sign (CLK, CE, RESET, BSIGN, bsign, );
  gowin_dsp_reg #(1,  ACCLOAD_REG0, MULT_RESET_MODE, "ACCLOAD_REG0") regacc0 (CLK, CE, RESET, ACCLOAD, accload_1, );

  gowin_dsp_extend #(18, 55) exta (a, asign, a_ext);
  gowin_dsp_extend #(36, 55) extb (b, bsign, b_ext);
  gowin_dsp_extend #(54, 55) extc (c, 1'b1, c_ext);
  assign product = a_ext * b_ext;

  gowin_dsp_reg #(55, PIPE_REG,     MULT_RESET_MODE, "PIPE_REG")     regp (CLK, CE, RESET, product, p, );
  gowin_dsp_reg #(1,  ACCLOAD_REG1, MULT_RESET_MODE, "ACCLOAD_REG1") regacc1 (CLK, CE, RESET, accload_1, accload, );

  assign alu = MODE == 0 ? p + (C_ADD_SUB ? -c_ext : c_ext) :
               MODE == 1 ? (accload ? acc : 55'd0) + p :
                           p + CASI;

  gowin_dsp_reg #(55, OUT_REG, MULT_RESET_MODE, "OUT_REG") regout (CLK, CE, RESET, alu, CASO, acc);
  assign DOUT = CASO[53:0];

  always @(accload) if (accload === 1'b1 && MODE == 1 && !OUT_REG)
    $fatal(1, "gowin_dsp_sim.v: %m: MULTALU36X18 accumulating (ACCLOAD = 1) with OUT_REG = 0 is not modelled");
endmodule

// MULTADDALU18X18 (4.4, Figure 4-13, Table 4-14): MULTADDALU18X18_MODE
//   0: DOUT = A0*B0 +/- A1*B1 +/- C    (B_ADD_SUB on A1*B1, C_ADD_SUB on C)
//   1: DOUT = ACC/0 + A0*B0 +/- A1*B1  (B_ADD_SUB on A1*B1)
//   2: DOUT = A0*B0 +/- A1*B1 + CASI   (B_ADD_SUB on A1*B1)
// ASEL[0]/BSEL[0] pick A0/B0 (0) or the shift inputs SIA/SIB (1). ASEL[1]/BSEL[1] pick A1/B1 (0)
// or the A0/B0 input registers' outputs (1). ASIGN[i]/BSIGN[i] are the signs of Ai/Bi. SOA is
// A1 after its input register, through the SOA register; SOB is B1 after its input register.
module MULTADDALU18X18(A0, B0, A1, B1, C, SIA, SIB, ASIGN, BSIGN, ASEL, BSEL, CASI, CE, CLK, RESET, ACCLOAD, DOUT, CASO, SOA, SOB);
  input  [17:0] A0;
  input  [17:0] B0;
  input  [17:0] A1;
  input  [17:0] B1;
  input  [53:0] C;
  input  [17:0] SIA, SIB;
  input  [1:0]  ASIGN, BSIGN;
  input  [1:0]  ASEL, BSEL;
  input  [54:0] CASI;
  input         CE;
  input         CLK;
  input         RESET;
  input         ACCLOAD;
  output [53:0] DOUT;
  output [54:0] CASO;
  output [17:0] SOA, SOB;
  parameter A0REG = 1'b0;
  parameter A1REG = 1'b0;
  parameter B0REG = 1'b0;
  parameter B1REG = 1'b0;
  parameter CREG = 1'b0;
  parameter PIPE0_REG = 1'b0;
  parameter PIPE1_REG = 1'b0;
  parameter OUT_REG = 1'b0;
  parameter ASIGN0_REG = 1'b0;
  parameter ASIGN1_REG = 1'b0;
  parameter ACCLOAD_REG0 = 1'b0;
  parameter ACCLOAD_REG1 = 1'b0;
  parameter BSIGN0_REG = 1'b0;
  parameter BSIGN1_REG = 1'b0;
  parameter SOA_REG = 1'b0;
  parameter B_ADD_SUB = 1'b0;
  parameter C_ADD_SUB = 1'b0;
  parameter MULTADDALU18X18_MODE = 0;
  parameter MULT_RESET_MODE = "SYNC";

  localparam MODE = MULTADDALU18X18_MODE;
  initial begin
    if (MODE > 2)
      $fatal(1, "gowin_dsp_sim.v: %m: MULTADDALU18X18_MODE = %0d is not modelled (0, 1 or 2)", MODE);
    if (B_ADD_SUB > 1)
      $fatal(1, "gowin_dsp_sim.v: %m: B_ADD_SUB = %0d is not modelled (0 or 1)", B_ADD_SUB);
    if (C_ADD_SUB > 1 || (C_ADD_SUB && MODE != 0))
      $fatal(1, "gowin_dsp_sim.v: %m: C_ADD_SUB = %0d is not modelled in mode %0d (only mode 0 has C)", C_ADD_SUB, MODE);
  end

  wire [17:0] a0, b0, a1, b1;
  wire [53:0] c;
  wire        asign0, asign1, bsign0, bsign1, accload_1, accload;
  wire [54:0] a0_ext, b0_ext, a1_ext, b1_ext, product0, product1, p0, p1, c_ext, acc, alu;

  gowin_dsp_reg #(18, A0REG,        MULT_RESET_MODE, "A0REG")        rega0 (CLK, CE, RESET, ASEL[0] ? SIA : A0, a0, );
  gowin_dsp_reg #(18, B0REG,        MULT_RESET_MODE, "B0REG")        regb0 (CLK, CE, RESET, BSEL[0] ? SIB : B0, b0, );
  gowin_dsp_reg #(18, A1REG,        MULT_RESET_MODE, "A1REG")        rega1 (CLK, CE, RESET, ASEL[1] ? a0 : A1, a1, );
  gowin_dsp_reg #(18, B1REG,        MULT_RESET_MODE, "B1REG")        regb1 (CLK, CE, RESET, BSEL[1] ? b0 : B1, b1, );
  gowin_dsp_reg #(54, CREG,         MULT_RESET_MODE, "CREG")         regc (CLK, CE, RESET, C, c, );
  gowin_dsp_reg #(1,  ASIGN0_REG,   MULT_RESET_MODE, "ASIGN0_REG")   rega0_sign (CLK, CE, RESET, ASIGN[0], asign0, );
  gowin_dsp_reg #(1,  ASIGN1_REG,   MULT_RESET_MODE, "ASIGN1_REG")   rega1_sign (CLK, CE, RESET, ASIGN[1], asign1, );
  gowin_dsp_reg #(1,  BSIGN0_REG,   MULT_RESET_MODE, "BSIGN0_REG")   regb0_sign (CLK, CE, RESET, BSIGN[0], bsign0, );
  gowin_dsp_reg #(1,  BSIGN1_REG,   MULT_RESET_MODE, "BSIGN1_REG")   regb1_sign (CLK, CE, RESET, BSIGN[1], bsign1, );
  gowin_dsp_reg #(1,  ACCLOAD_REG0, MULT_RESET_MODE, "ACCLOAD_REG0") regacc0 (CLK, CE, RESET, ACCLOAD, accload_1, );

  gowin_dsp_extend #(18, 55) exta0 (a0, asign0, a0_ext);
  gowin_dsp_extend #(18, 55) extb0 (b0, bsign0, b0_ext);
  gowin_dsp_extend #(18, 55) exta1 (a1, asign1, a1_ext);
  gowin_dsp_extend #(18, 55) extb1 (b1, bsign1, b1_ext);
  gowin_dsp_extend #(54, 55) extc  (c, 1'b1, c_ext);
  assign product0 = a0_ext * b0_ext;
  assign product1 = a1_ext * b1_ext;

  gowin_dsp_reg #(55, PIPE0_REG,    MULT_RESET_MODE, "PIPE0_REG")    regp0 (CLK, CE, RESET, product0, p0, );
  gowin_dsp_reg #(55, PIPE1_REG,    MULT_RESET_MODE, "PIPE1_REG")    regp1 (CLK, CE, RESET, product1, p1, );
  gowin_dsp_reg #(1,  ACCLOAD_REG1, MULT_RESET_MODE, "ACCLOAD_REG1") regacc1 (CLK, CE, RESET, accload_1, accload, );

  wire [54:0] sum = p0 + (B_ADD_SUB ? -p1 : p1);
  assign alu = MODE == 0 ? sum + (C_ADD_SUB ? -c_ext : c_ext) :
               MODE == 1 ? (accload ? acc : 55'd0) + sum :
                           sum + CASI;

  gowin_dsp_reg #(55, OUT_REG, MULT_RESET_MODE, "OUT_REG") regout (CLK, CE, RESET, alu, CASO, acc);
  assign DOUT = CASO[53:0];
  gowin_dsp_reg #(18, SOA_REG, MULT_RESET_MODE, "SOA_REG") regsd (CLK, CE, RESET, a1, SOA, );
  assign SOB = b1;

  always @(accload) if (accload === 1'b1 && MODE == 1 && !OUT_REG)
    $fatal(1, "gowin_dsp_sim.v: %m: MULTADDALU18X18 accumulating (ACCLOAD = 1) with OUT_REG = 0 is not modelled");
endmodule


// ---------------------------------------------------------------------------------------------
// ALU54D (UG287 4.1, Figure 4-1, Table 4-2): a 54-bit adder. ALUD_MODE (Table 4-2 calls it
// ALUMODE; yosys and the open-source tools call it ALUD_MODE)
//   0: DOUT = ACC/0 +/- B +/- A        (B_ADD_SUB on B, C_ADD_SUB on A)
//   1: DOUT = ACC/0 +/- B + CASI       (B_ADD_SUB on B)
//   2: DOUT = A +/- B + CASI           (B_ADD_SUB on B)
module ALU54D(A, B, ASIGN, BSIGN, ACCLOAD, CASI, CLK, CE, RESET, DOUT, CASO);
  input  [53:0] A, B;
  input         ASIGN, BSIGN;
  input         ACCLOAD;
  input  [54:0] CASI;
  input         CLK, CE, RESET;
  output [53:0] DOUT;
  output [54:0] CASO;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter ASIGN_REG = 1'b0;
  parameter BSIGN_REG = 1'b0;
  parameter ACCLOAD_REG = 1'b0;
  parameter OUT_REG = 1'b0;
  parameter B_ADD_SUB = 1'b0;
  parameter C_ADD_SUB = 1'b0;
  parameter ALUD_MODE = 0;
  parameter ALU_RESET_MODE = "SYNC";
  parameter ALUMODE = -1;  // Table 4-2's name for ALUD_MODE: refused below, so it can't be mistaken for it

  localparam MODE = ALUD_MODE;
  initial begin
    if (ALUMODE != -1)
      $fatal(1, "gowin_dsp_sim.v: %m: ALU54D parameter ALUMODE is not used: give the mode as ALUD_MODE");
    if (MODE > 2)
      $fatal(1, "gowin_dsp_sim.v: %m: ALUD_MODE = %0d is not modelled (0, 1 or 2)", MODE);
    if (B_ADD_SUB > 1)
      $fatal(1, "gowin_dsp_sim.v: %m: B_ADD_SUB = %0d is not modelled (0 or 1)", B_ADD_SUB);
    if (C_ADD_SUB > 1 || (C_ADD_SUB && MODE != 0))
      $fatal(1, "gowin_dsp_sim.v: %m: C_ADD_SUB = %0d is not modelled in mode %0d (only mode 0 uses it)", C_ADD_SUB, MODE);
  end

  wire [53:0] a, b;
  wire        asign, bsign, accload;
  wire [54:0] a_ext, b_ext, acc, alu;

  gowin_dsp_reg #(54, AREG,        ALU_RESET_MODE, "AREG")        rega (CLK, CE, RESET, A, a, );
  gowin_dsp_reg #(54, BREG,        ALU_RESET_MODE, "BREG")        regb (CLK, CE, RESET, B, b, );
  gowin_dsp_reg #(1,  ASIGN_REG,   ALU_RESET_MODE, "ASIGN_REG")   rega_sign (CLK, CE, RESET, ASIGN, asign, );
  gowin_dsp_reg #(1,  BSIGN_REG,   ALU_RESET_MODE, "BSIGN_REG")   regb_sign (CLK, CE, RESET, BSIGN, bsign, );
  gowin_dsp_reg #(1,  ACCLOAD_REG, ALU_RESET_MODE, "ACCLOAD_REG") regacc (CLK, CE, RESET, ACCLOAD, accload, );

  gowin_dsp_extend #(54, 55) exta (a, asign, a_ext);
  gowin_dsp_extend #(54, 55) extb (b, bsign, b_ext);

  wire [54:0] acc_or_0 = accload ? acc : 55'd0;
  wire [54:0] b_signed = B_ADD_SUB ? -b_ext : b_ext;
  assign alu = MODE == 0 ? acc_or_0 + b_signed + (C_ADD_SUB ? -a_ext : a_ext) :
               MODE == 1 ? acc_or_0 + b_signed + CASI :
                           a_ext + b_signed + CASI;

  gowin_dsp_reg #(55, OUT_REG, ALU_RESET_MODE, "OUT_REG") regout (CLK, CE, RESET, alu, CASO, acc);
  assign DOUT = CASO[53:0];

  always @(accload) if (accload === 1'b1 && MODE != 2 && !OUT_REG)
    $fatal(1, "gowin_dsp_sim.v: %m: ALU54D accumulating (ACCLOAD = 1) with OUT_REG = 0 is not modelled");
endmodule


// ---------------------------------------------------------------------------------------------
// Pre-adders (UG287 4.5, Figures 4-15 and 4-17, Tables 4-16 and 4-18): DOUT = A + B or A - B
// (ADD_SUB 0 or 1), wrapping around in DOUT's width. ASEL picks A (0) or the shift input SI (1);
// BSEL_MODE picks B (0) or the backward shift input SBI (1, the default). SO is A after its input
// register, through the shift-out register (SOREG); SBO is B after its input register.

module gowin_dsp_padd #(parameter N = 9, parameter AREG = 0, parameter BREG = 0,
                        parameter ADD_SUB = 0, parameter RESET_MODE = "SYNC",
                        parameter BSEL_MODE = 1, parameter SOREG = 0)
                       (input [N-1:0] A, input [N-1:0] B, input ASEL,
                        input CE, input CLK, input RESET, input [N-1:0] SI, input [N-1:0] SBI,
                        output [N-1:0] SO, output [N-1:0] SBO, output [N-1:0] DOUT);
  initial begin
    if (ADD_SUB > 1)
      $fatal(1, "gowin_dsp_sim.v: %m: ADD_SUB = %0d is not modelled (0 or 1)", ADD_SUB);
    if (BSEL_MODE > 1)
      $fatal(1, "gowin_dsp_sim.v: %m: BSEL_MODE = %0d is not modelled (0 or 1)", BSEL_MODE);
  end

  wire [N-1:0] a, b;
  gowin_dsp_reg #(N, AREG,  RESET_MODE, "AREG")  rega  (CLK, CE, RESET, ASEL ? SI : A, a, );
  gowin_dsp_reg #(N, BREG,  RESET_MODE, "BREG")  regb  (CLK, CE, RESET, BSEL_MODE ? SBI : B, b, );
  gowin_dsp_reg #(N, SOREG, RESET_MODE, "SOREG") regsd (CLK, CE, RESET, a, SO, );
  assign SBO = b;
  assign DOUT = ADD_SUB ? a - b : a + b;
endmodule

module PADD9(A, B, ASEL, CE, CLK, RESET, SI, SBI, SO, SBO, DOUT);
  input  [8:0] A;
  input  [8:0] B;
  input        ASEL;
  input        CE, CLK, RESET;
  input  [8:0] SI, SBI;
  output [8:0] SO, SBO;
  output [8:0] DOUT;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter ADD_SUB = 1'b0;
  parameter PADD_RESET_MODE = "SYNC";
  parameter BSEL_MODE = 1'b1;
  parameter SOREG = 1'b0;

  gowin_dsp_padd #(9, AREG, BREG, ADD_SUB, PADD_RESET_MODE, BSEL_MODE, SOREG)
    padd (A, B, ASEL, CE, CLK, RESET, SI, SBI, SO, SBO, DOUT);
endmodule

module PADD18(A, B, ASEL, CE, CLK, RESET, SI, SBI, SO, SBO, DOUT);
  input  [17:0] A;
  input  [17:0] B;
  input         ASEL;
  input         CE, CLK, RESET;
  input  [17:0] SI, SBI;
  output [17:0] SO, SBO;
  output [17:0] DOUT;
  parameter AREG = 1'b0;
  parameter BREG = 1'b0;
  parameter ADD_SUB = 1'b0;
  parameter PADD_RESET_MODE = "SYNC";
  parameter BSEL_MODE = 1'b1;
  parameter SOREG = 1'b0;

  gowin_dsp_padd #(18, AREG, BREG, ADD_SUB, PADD_RESET_MODE, BSEL_MODE, SOREG)
    padd (A, B, ASEL, CE, CLK, RESET, SI, SBI, SO, SBO, DOUT);
endmodule
