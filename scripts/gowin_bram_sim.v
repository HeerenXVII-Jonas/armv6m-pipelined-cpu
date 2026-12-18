// Simulation models of the Gowin GW2A block RAM cells that `synth_gowin` puts in a netlist (SP,
// SPX9, SDPB, SDPX9B, DPB, DPX9B), and of the ROM cells pROM and pROMX9, for gate-level
// simulation (`just test-programs-synth`).
//
// yosys's gowin/cells_sim.v (oss-cad-suite 2026-06-14 and 2026-10-12) has empty placeholders for
// SP and SPX9, and nothing for the others. So a netlist that uses block RAM either doesn't
// compile, or its memory never returns any data. The justfile's _build-synth renames the two
// placeholders in its copy of cells_sim.v and appends this file.
//
// Each cell is a thin wrapper around one model, GOWIN_BSRAM, at the end of this file. The
// behaviour comes from Gowin's UG285 ("BSRAM & SSRAM User Guide", version 1.3.7E): section
// numbers below are UG285's. In short:
//
// - A block RAM holds 16 Kbit (SP, SDPB, DPB, pROM) or 18 Kbit (the X9 cells, whose bytes have a
//   9th bit). It has one port (SP, pROM), or two: A writes and B reads (SDPB), or both do both
//   (DPB). A port is 1, 2, 4, 8, 16 or 32 bits wide (X9 cells: 9, 18 or 36) (§2.2).
// - Everything happens on a rising clock edge. With CE high, a port writes DI (WRE high) or
//   reads the word at AD. AD is 14 bits, and a wide port ignores its low bits: a 32-bit port's
//   word is AD[13:5] (Table 2-2). For a 16- or 18-bit port, AD[1:0] are byte write enables, and
//   for a 32- or 36-bit port, AD[3:0] are (bit i enables byte i). That's from UG285's SDPB
//   example (§3.3), and it's how yosys's brams_map.v uses them.
// - DO comes from the port's output latch. A read loads it with the word. A write leaves it alone
//   (WRITE_MODE 0, "normal"), loads the new word (1, "write-through") or loads the word as it was
//   before the write (2, "read-before-write"; not on DPB/DPX9B, §3.1). So the data is on DO just
//   after the clock edge (Figures 3-1 to 3-9; the write modes are described in the GW2A
//   datasheet, DS102 §2.4.6). With READ_MODE 1 ("pipeline"), DO comes from an output register
//   instead, which copies the latch at each clock edge where OCE is high: one cycle later.
// - RESET clears the latch and the output register to 0, at the clock edge (RESET_MODE "SYNC")
//   or straight away ("ASYNC"), whatever CE and OCE are (§4).
// - On SP and SPX9 with RESET_MODE "SYNC", a write at an edge where RESET is high is dropped: the
//   word keeps its old value (and DO resets). UG285 §4 forbids writing then; this is what the
//   chip was seen to do. RTL simulation does the write, so the model prints a warning the first
//   time it happens, and a count at the end of the simulation. With "ASYNC" the write happens.
// - A port only works when its BLKSEL pins equal its BLK_SEL parameter. Otherwise it acts as if
//   CE were low.
// - At power-up the memory holds INIT_RAM_00 to INIT_RAM_3F (INIT_RAM_00's bit 0 is the
//   memory's bit 0, as yosys's brams_map.v writes them), and DO is 0 (yosys's brams.txt
//   counts on that: "rdinit zero").
//
// UG285 forbids some things, and this model doesn't guess what the chip does then:
// - A port reading bits that the other port writes at the same clock edge (§3.1, §3.3) gets X
//   in those bits. A bit both ports write at once becomes X. Icarus shows X; Verilator turns
//   each X into a random value. (Only the bits being written: yosys relies on that when the
//   two ports have different widths.)
// - RESET high on a DPB or DPX9B port at an edge where that port writes (§4) stops the
//   simulation.
// Other cases this model doesn't cover stop the simulation too, with a message naming the cell
// and the reason: parameter values UG285 doesn't list, and an SDPB's or DPB's two clock pins
// wired to different signals. DO bits above a port's width are X.

module SP (DO, DI, BLKSEL, AD, WRE, CLK, CE, OCE, RESET);
  output [31:0] DO;
  input  [31:0] DI;
  input  [2:0]  BLKSEL;
  input  [13:0] AD;
  input         WRE, CLK, CE, OCE, RESET;
  parameter READ_MODE = 1'b0;
  parameter WRITE_MODE = 2'b00;
  parameter BIT_WIDTH = 32;
  parameter BLK_SEL = 3'b000;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 256'h0, INIT_RAM_01 = 256'h0, INIT_RAM_02 = 256'h0, INIT_RAM_03 = 256'h0;
  parameter INIT_RAM_04 = 256'h0, INIT_RAM_05 = 256'h0, INIT_RAM_06 = 256'h0, INIT_RAM_07 = 256'h0;
  parameter INIT_RAM_08 = 256'h0, INIT_RAM_09 = 256'h0, INIT_RAM_0A = 256'h0, INIT_RAM_0B = 256'h0;
  parameter INIT_RAM_0C = 256'h0, INIT_RAM_0D = 256'h0, INIT_RAM_0E = 256'h0, INIT_RAM_0F = 256'h0;
  parameter INIT_RAM_10 = 256'h0, INIT_RAM_11 = 256'h0, INIT_RAM_12 = 256'h0, INIT_RAM_13 = 256'h0;
  parameter INIT_RAM_14 = 256'h0, INIT_RAM_15 = 256'h0, INIT_RAM_16 = 256'h0, INIT_RAM_17 = 256'h0;
  parameter INIT_RAM_18 = 256'h0, INIT_RAM_19 = 256'h0, INIT_RAM_1A = 256'h0, INIT_RAM_1B = 256'h0;
  parameter INIT_RAM_1C = 256'h0, INIT_RAM_1D = 256'h0, INIT_RAM_1E = 256'h0, INIT_RAM_1F = 256'h0;
  parameter INIT_RAM_20 = 256'h0, INIT_RAM_21 = 256'h0, INIT_RAM_22 = 256'h0, INIT_RAM_23 = 256'h0;
  parameter INIT_RAM_24 = 256'h0, INIT_RAM_25 = 256'h0, INIT_RAM_26 = 256'h0, INIT_RAM_27 = 256'h0;
  parameter INIT_RAM_28 = 256'h0, INIT_RAM_29 = 256'h0, INIT_RAM_2A = 256'h0, INIT_RAM_2B = 256'h0;
  parameter INIT_RAM_2C = 256'h0, INIT_RAM_2D = 256'h0, INIT_RAM_2E = 256'h0, INIT_RAM_2F = 256'h0;
  parameter INIT_RAM_30 = 256'h0, INIT_RAM_31 = 256'h0, INIT_RAM_32 = 256'h0, INIT_RAM_33 = 256'h0;
  parameter INIT_RAM_34 = 256'h0, INIT_RAM_35 = 256'h0, INIT_RAM_36 = 256'h0, INIT_RAM_37 = 256'h0;
  parameter INIT_RAM_38 = 256'h0, INIT_RAM_39 = 256'h0, INIT_RAM_3A = 256'h0, INIT_RAM_3B = 256'h0;
  parameter INIT_RAM_3C = 256'h0, INIT_RAM_3D = 256'h0, INIT_RAM_3E = 256'h0, INIT_RAM_3F = 256'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [16383:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };
  wire [35:0] do_a;
  assign DO = do_a[31:0];

  GOWIN_BSRAM #(.CELL("SP"), .PARAMS_A("BIT_WIDTH, READ_MODE, WRITE_MODE"), .X9(0), .INIT(INIT),
                .RESET_MODE(RESET_MODE), .WIDTH_A(BIT_WIDTH), .READ_MODE_A(READ_MODE),
                .WRITE_MODE_A(WRITE_MODE), .BLK_SEL_A(BLK_SEL))
    ram (.CLKA(CLK), .CEA(CE), .OCEA(OCE), .RESETA(RESET), .WREA(WRE), .ADA(AD),
         .DIA({4'b0, DI}), .BLKSELA(BLKSEL), .DOA(do_a),
         .CLKB(1'b0), .CEB(1'b0), .OCEB(1'b0), .RESETB(1'b0), .WREB(1'b0), .ADB(14'd0),
         .DIB(36'd0), .BLKSELB(3'd0), .DOB());
endmodule

module SPX9 (DO, DI, BLKSEL, AD, WRE, CLK, CE, OCE, RESET);
  output [35:0] DO;
  input  [35:0] DI;
  input  [2:0]  BLKSEL;
  input  [13:0] AD;
  input         WRE, CLK, CE, OCE, RESET;
  parameter READ_MODE = 1'b0;
  parameter WRITE_MODE = 2'b00;
  parameter BIT_WIDTH = 36;
  parameter BLK_SEL = 3'b000;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 288'h0, INIT_RAM_01 = 288'h0, INIT_RAM_02 = 288'h0, INIT_RAM_03 = 288'h0;
  parameter INIT_RAM_04 = 288'h0, INIT_RAM_05 = 288'h0, INIT_RAM_06 = 288'h0, INIT_RAM_07 = 288'h0;
  parameter INIT_RAM_08 = 288'h0, INIT_RAM_09 = 288'h0, INIT_RAM_0A = 288'h0, INIT_RAM_0B = 288'h0;
  parameter INIT_RAM_0C = 288'h0, INIT_RAM_0D = 288'h0, INIT_RAM_0E = 288'h0, INIT_RAM_0F = 288'h0;
  parameter INIT_RAM_10 = 288'h0, INIT_RAM_11 = 288'h0, INIT_RAM_12 = 288'h0, INIT_RAM_13 = 288'h0;
  parameter INIT_RAM_14 = 288'h0, INIT_RAM_15 = 288'h0, INIT_RAM_16 = 288'h0, INIT_RAM_17 = 288'h0;
  parameter INIT_RAM_18 = 288'h0, INIT_RAM_19 = 288'h0, INIT_RAM_1A = 288'h0, INIT_RAM_1B = 288'h0;
  parameter INIT_RAM_1C = 288'h0, INIT_RAM_1D = 288'h0, INIT_RAM_1E = 288'h0, INIT_RAM_1F = 288'h0;
  parameter INIT_RAM_20 = 288'h0, INIT_RAM_21 = 288'h0, INIT_RAM_22 = 288'h0, INIT_RAM_23 = 288'h0;
  parameter INIT_RAM_24 = 288'h0, INIT_RAM_25 = 288'h0, INIT_RAM_26 = 288'h0, INIT_RAM_27 = 288'h0;
  parameter INIT_RAM_28 = 288'h0, INIT_RAM_29 = 288'h0, INIT_RAM_2A = 288'h0, INIT_RAM_2B = 288'h0;
  parameter INIT_RAM_2C = 288'h0, INIT_RAM_2D = 288'h0, INIT_RAM_2E = 288'h0, INIT_RAM_2F = 288'h0;
  parameter INIT_RAM_30 = 288'h0, INIT_RAM_31 = 288'h0, INIT_RAM_32 = 288'h0, INIT_RAM_33 = 288'h0;
  parameter INIT_RAM_34 = 288'h0, INIT_RAM_35 = 288'h0, INIT_RAM_36 = 288'h0, INIT_RAM_37 = 288'h0;
  parameter INIT_RAM_38 = 288'h0, INIT_RAM_39 = 288'h0, INIT_RAM_3A = 288'h0, INIT_RAM_3B = 288'h0;
  parameter INIT_RAM_3C = 288'h0, INIT_RAM_3D = 288'h0, INIT_RAM_3E = 288'h0, INIT_RAM_3F = 288'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [18431:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };

  GOWIN_BSRAM #(.CELL("SPX9"), .PARAMS_A("BIT_WIDTH, READ_MODE, WRITE_MODE"), .X9(1), .INIT(INIT),
                .RESET_MODE(RESET_MODE), .WIDTH_A(BIT_WIDTH), .READ_MODE_A(READ_MODE),
                .WRITE_MODE_A(WRITE_MODE), .BLK_SEL_A(BLK_SEL))
    ram (.CLKA(CLK), .CEA(CE), .OCEA(OCE), .RESETA(RESET), .WREA(WRE), .ADA(AD),
         .DIA(DI), .BLKSELA(BLKSEL), .DOA(DO),
         .CLKB(1'b0), .CEB(1'b0), .OCEB(1'b0), .RESETB(1'b0), .WREB(1'b0), .ADB(14'd0),
         .DIB(36'd0), .BLKSELB(3'd0), .DOB());
endmodule

// Semi-dual port: port A only writes (whenever CEA is high: it has no WRE), port B only reads.
// RESETA does nothing: port A has no output to reset.
module SDPB (CLKA, CEA, CLKB, CEB, OCE, RESETA, RESETB, ADA, ADB, DI, BLKSELA, BLKSELB, DO);
  input         CLKA, CEA, CLKB, CEB, OCE, RESETA, RESETB;
  input  [13:0] ADA, ADB;
  input  [31:0] DI;
  input  [2:0]  BLKSELA, BLKSELB;
  output [31:0] DO;
  parameter READ_MODE = 1'b0;
  parameter BIT_WIDTH_0 = 32;
  parameter BIT_WIDTH_1 = 32;
  parameter BLK_SEL_0 = 3'b000;
  parameter BLK_SEL_1 = 3'b000;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 256'h0, INIT_RAM_01 = 256'h0, INIT_RAM_02 = 256'h0, INIT_RAM_03 = 256'h0;
  parameter INIT_RAM_04 = 256'h0, INIT_RAM_05 = 256'h0, INIT_RAM_06 = 256'h0, INIT_RAM_07 = 256'h0;
  parameter INIT_RAM_08 = 256'h0, INIT_RAM_09 = 256'h0, INIT_RAM_0A = 256'h0, INIT_RAM_0B = 256'h0;
  parameter INIT_RAM_0C = 256'h0, INIT_RAM_0D = 256'h0, INIT_RAM_0E = 256'h0, INIT_RAM_0F = 256'h0;
  parameter INIT_RAM_10 = 256'h0, INIT_RAM_11 = 256'h0, INIT_RAM_12 = 256'h0, INIT_RAM_13 = 256'h0;
  parameter INIT_RAM_14 = 256'h0, INIT_RAM_15 = 256'h0, INIT_RAM_16 = 256'h0, INIT_RAM_17 = 256'h0;
  parameter INIT_RAM_18 = 256'h0, INIT_RAM_19 = 256'h0, INIT_RAM_1A = 256'h0, INIT_RAM_1B = 256'h0;
  parameter INIT_RAM_1C = 256'h0, INIT_RAM_1D = 256'h0, INIT_RAM_1E = 256'h0, INIT_RAM_1F = 256'h0;
  parameter INIT_RAM_20 = 256'h0, INIT_RAM_21 = 256'h0, INIT_RAM_22 = 256'h0, INIT_RAM_23 = 256'h0;
  parameter INIT_RAM_24 = 256'h0, INIT_RAM_25 = 256'h0, INIT_RAM_26 = 256'h0, INIT_RAM_27 = 256'h0;
  parameter INIT_RAM_28 = 256'h0, INIT_RAM_29 = 256'h0, INIT_RAM_2A = 256'h0, INIT_RAM_2B = 256'h0;
  parameter INIT_RAM_2C = 256'h0, INIT_RAM_2D = 256'h0, INIT_RAM_2E = 256'h0, INIT_RAM_2F = 256'h0;
  parameter INIT_RAM_30 = 256'h0, INIT_RAM_31 = 256'h0, INIT_RAM_32 = 256'h0, INIT_RAM_33 = 256'h0;
  parameter INIT_RAM_34 = 256'h0, INIT_RAM_35 = 256'h0, INIT_RAM_36 = 256'h0, INIT_RAM_37 = 256'h0;
  parameter INIT_RAM_38 = 256'h0, INIT_RAM_39 = 256'h0, INIT_RAM_3A = 256'h0, INIT_RAM_3B = 256'h0;
  parameter INIT_RAM_3C = 256'h0, INIT_RAM_3D = 256'h0, INIT_RAM_3E = 256'h0, INIT_RAM_3F = 256'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [16383:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };
  wire [35:0] do_b;
  assign DO = do_b[31:0];

  GOWIN_BSRAM #(.CELL("SDPB"), .PARAMS_A("BIT_WIDTH_0"), .PARAMS_B("BIT_WIDTH_1, READ_MODE"),
                .X9(0), .INIT(INIT), .RESET_MODE(RESET_MODE), .TWO_PORTS(1),
                .WIDTH_A(BIT_WIDTH_0), .BLK_SEL_A(BLK_SEL_0),
                .WIDTH_B(BIT_WIDTH_1), .READ_MODE_B(READ_MODE), .BLK_SEL_B(BLK_SEL_1))
    ram (.CLKA(CLKA), .CEA(CEA), .OCEA(1'b0), .RESETA(1'b0), .WREA(1'b1), .ADA(ADA),
         .DIA({4'b0, DI}), .BLKSELA(BLKSELA), .DOA(),
         .CLKB(CLKB), .CEB(CEB), .OCEB(OCE), .RESETB(RESETB), .WREB(1'b0), .ADB(ADB),
         .DIB(36'd0), .BLKSELB(BLKSELB), .DOB(do_b));
endmodule

module SDPX9B (CLKA, CEA, CLKB, CEB, OCE, RESETA, RESETB, ADA, ADB, BLKSELA, BLKSELB, DI, DO);
  input         CLKA, CEA, CLKB, CEB, OCE, RESETA, RESETB;
  input  [13:0] ADA, ADB;
  input  [2:0]  BLKSELA, BLKSELB;
  input  [35:0] DI;
  output [35:0] DO;
  parameter READ_MODE = 1'b0;
  parameter BIT_WIDTH_0 = 36;
  parameter BIT_WIDTH_1 = 36;
  parameter BLK_SEL_0 = 3'b000;
  parameter BLK_SEL_1 = 3'b000;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 288'h0, INIT_RAM_01 = 288'h0, INIT_RAM_02 = 288'h0, INIT_RAM_03 = 288'h0;
  parameter INIT_RAM_04 = 288'h0, INIT_RAM_05 = 288'h0, INIT_RAM_06 = 288'h0, INIT_RAM_07 = 288'h0;
  parameter INIT_RAM_08 = 288'h0, INIT_RAM_09 = 288'h0, INIT_RAM_0A = 288'h0, INIT_RAM_0B = 288'h0;
  parameter INIT_RAM_0C = 288'h0, INIT_RAM_0D = 288'h0, INIT_RAM_0E = 288'h0, INIT_RAM_0F = 288'h0;
  parameter INIT_RAM_10 = 288'h0, INIT_RAM_11 = 288'h0, INIT_RAM_12 = 288'h0, INIT_RAM_13 = 288'h0;
  parameter INIT_RAM_14 = 288'h0, INIT_RAM_15 = 288'h0, INIT_RAM_16 = 288'h0, INIT_RAM_17 = 288'h0;
  parameter INIT_RAM_18 = 288'h0, INIT_RAM_19 = 288'h0, INIT_RAM_1A = 288'h0, INIT_RAM_1B = 288'h0;
  parameter INIT_RAM_1C = 288'h0, INIT_RAM_1D = 288'h0, INIT_RAM_1E = 288'h0, INIT_RAM_1F = 288'h0;
  parameter INIT_RAM_20 = 288'h0, INIT_RAM_21 = 288'h0, INIT_RAM_22 = 288'h0, INIT_RAM_23 = 288'h0;
  parameter INIT_RAM_24 = 288'h0, INIT_RAM_25 = 288'h0, INIT_RAM_26 = 288'h0, INIT_RAM_27 = 288'h0;
  parameter INIT_RAM_28 = 288'h0, INIT_RAM_29 = 288'h0, INIT_RAM_2A = 288'h0, INIT_RAM_2B = 288'h0;
  parameter INIT_RAM_2C = 288'h0, INIT_RAM_2D = 288'h0, INIT_RAM_2E = 288'h0, INIT_RAM_2F = 288'h0;
  parameter INIT_RAM_30 = 288'h0, INIT_RAM_31 = 288'h0, INIT_RAM_32 = 288'h0, INIT_RAM_33 = 288'h0;
  parameter INIT_RAM_34 = 288'h0, INIT_RAM_35 = 288'h0, INIT_RAM_36 = 288'h0, INIT_RAM_37 = 288'h0;
  parameter INIT_RAM_38 = 288'h0, INIT_RAM_39 = 288'h0, INIT_RAM_3A = 288'h0, INIT_RAM_3B = 288'h0;
  parameter INIT_RAM_3C = 288'h0, INIT_RAM_3D = 288'h0, INIT_RAM_3E = 288'h0, INIT_RAM_3F = 288'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [18431:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };

  GOWIN_BSRAM #(.CELL("SDPX9B"), .PARAMS_A("BIT_WIDTH_0"), .PARAMS_B("BIT_WIDTH_1, READ_MODE"),
                .X9(1), .INIT(INIT), .RESET_MODE(RESET_MODE), .TWO_PORTS(1),
                .WIDTH_A(BIT_WIDTH_0), .BLK_SEL_A(BLK_SEL_0),
                .WIDTH_B(BIT_WIDTH_1), .READ_MODE_B(READ_MODE), .BLK_SEL_B(BLK_SEL_1))
    ram (.CLKA(CLKA), .CEA(CEA), .OCEA(1'b0), .RESETA(1'b0), .WREA(1'b1), .ADA(ADA),
         .DIA(DI), .BLKSELA(BLKSELA), .DOA(),
         .CLKB(CLKB), .CEB(CEB), .OCEB(OCE), .RESETB(RESETB), .WREB(1'b0), .ADB(ADB),
         .DIB(36'd0), .BLKSELB(BLKSELB), .DOB(DO));
endmodule

// True dual port: A and B each read and write. Ports are at most 16 bits (DPX9B: 18) wide.
module DPB (CLKA, CEA, CLKB, CEB, OCEA, OCEB, RESETA, RESETB, WREA, WREB, ADA, ADB, BLKSELA,
            BLKSELB, DIA, DIB, DOA, DOB);
  input         CLKA, CEA, CLKB, CEB, OCEA, OCEB, RESETA, RESETB, WREA, WREB;
  input  [13:0] ADA, ADB;
  input  [2:0]  BLKSELA, BLKSELB;
  input  [15:0] DIA, DIB;
  output [15:0] DOA, DOB;
  parameter READ_MODE0 = 1'b0;
  parameter READ_MODE1 = 1'b0;
  parameter WRITE_MODE0 = 2'b00;
  parameter WRITE_MODE1 = 2'b00;
  parameter BIT_WIDTH_0 = 16;
  parameter BIT_WIDTH_1 = 16;
  parameter BLK_SEL_0 = 3'b000;
  parameter BLK_SEL_1 = 3'b000;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 256'h0, INIT_RAM_01 = 256'h0, INIT_RAM_02 = 256'h0, INIT_RAM_03 = 256'h0;
  parameter INIT_RAM_04 = 256'h0, INIT_RAM_05 = 256'h0, INIT_RAM_06 = 256'h0, INIT_RAM_07 = 256'h0;
  parameter INIT_RAM_08 = 256'h0, INIT_RAM_09 = 256'h0, INIT_RAM_0A = 256'h0, INIT_RAM_0B = 256'h0;
  parameter INIT_RAM_0C = 256'h0, INIT_RAM_0D = 256'h0, INIT_RAM_0E = 256'h0, INIT_RAM_0F = 256'h0;
  parameter INIT_RAM_10 = 256'h0, INIT_RAM_11 = 256'h0, INIT_RAM_12 = 256'h0, INIT_RAM_13 = 256'h0;
  parameter INIT_RAM_14 = 256'h0, INIT_RAM_15 = 256'h0, INIT_RAM_16 = 256'h0, INIT_RAM_17 = 256'h0;
  parameter INIT_RAM_18 = 256'h0, INIT_RAM_19 = 256'h0, INIT_RAM_1A = 256'h0, INIT_RAM_1B = 256'h0;
  parameter INIT_RAM_1C = 256'h0, INIT_RAM_1D = 256'h0, INIT_RAM_1E = 256'h0, INIT_RAM_1F = 256'h0;
  parameter INIT_RAM_20 = 256'h0, INIT_RAM_21 = 256'h0, INIT_RAM_22 = 256'h0, INIT_RAM_23 = 256'h0;
  parameter INIT_RAM_24 = 256'h0, INIT_RAM_25 = 256'h0, INIT_RAM_26 = 256'h0, INIT_RAM_27 = 256'h0;
  parameter INIT_RAM_28 = 256'h0, INIT_RAM_29 = 256'h0, INIT_RAM_2A = 256'h0, INIT_RAM_2B = 256'h0;
  parameter INIT_RAM_2C = 256'h0, INIT_RAM_2D = 256'h0, INIT_RAM_2E = 256'h0, INIT_RAM_2F = 256'h0;
  parameter INIT_RAM_30 = 256'h0, INIT_RAM_31 = 256'h0, INIT_RAM_32 = 256'h0, INIT_RAM_33 = 256'h0;
  parameter INIT_RAM_34 = 256'h0, INIT_RAM_35 = 256'h0, INIT_RAM_36 = 256'h0, INIT_RAM_37 = 256'h0;
  parameter INIT_RAM_38 = 256'h0, INIT_RAM_39 = 256'h0, INIT_RAM_3A = 256'h0, INIT_RAM_3B = 256'h0;
  parameter INIT_RAM_3C = 256'h0, INIT_RAM_3D = 256'h0, INIT_RAM_3E = 256'h0, INIT_RAM_3F = 256'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [16383:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };
  wire [35:0] do_a, do_b;
  assign DOA = do_a[15:0];
  assign DOB = do_b[15:0];

  GOWIN_BSRAM #(.CELL("DPB"), .PARAMS_A("BIT_WIDTH_0, READ_MODE0, WRITE_MODE0"),
                .PARAMS_B("BIT_WIDTH_1, READ_MODE1, WRITE_MODE1"), .X9(0), .MAX_WIDTH(16),
                .MAX_WRITE_MODE(1), .INIT(INIT), .RESET_MODE(RESET_MODE), .TWO_PORTS(1),
                .WIDTH_A(BIT_WIDTH_0), .READ_MODE_A(READ_MODE0), .WRITE_MODE_A(WRITE_MODE0),
                .BLK_SEL_A(BLK_SEL_0),
                .WIDTH_B(BIT_WIDTH_1), .READ_MODE_B(READ_MODE1), .WRITE_MODE_B(WRITE_MODE1),
                .BLK_SEL_B(BLK_SEL_1))
    ram (.CLKA(CLKA), .CEA(CEA), .OCEA(OCEA), .RESETA(RESETA), .WREA(WREA), .ADA(ADA),
         .DIA({20'b0, DIA}), .BLKSELA(BLKSELA), .DOA(do_a),
         .CLKB(CLKB), .CEB(CEB), .OCEB(OCEB), .RESETB(RESETB), .WREB(WREB), .ADB(ADB),
         .DIB({20'b0, DIB}), .BLKSELB(BLKSELB), .DOB(do_b));
endmodule

module DPX9B (CLKA, CEA, CLKB, CEB, OCEA, OCEB, RESETA, RESETB, WREA, WREB, ADA, ADB, DIA, DIB,
              BLKSELA, BLKSELB, DOA, DOB);
  input         CLKA, CEA, CLKB, CEB, OCEA, OCEB, RESETA, RESETB, WREA, WREB;
  input  [13:0] ADA, ADB;
  input  [17:0] DIA, DIB;
  input  [2:0]  BLKSELA, BLKSELB;
  output [17:0] DOA, DOB;
  parameter READ_MODE0 = 1'b0;
  parameter READ_MODE1 = 1'b0;
  parameter WRITE_MODE0 = 2'b00;
  parameter WRITE_MODE1 = 2'b00;
  parameter BIT_WIDTH_0 = 18;
  parameter BIT_WIDTH_1 = 18;
  parameter BLK_SEL_0 = 3'b000;
  parameter BLK_SEL_1 = 3'b000;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 288'h0, INIT_RAM_01 = 288'h0, INIT_RAM_02 = 288'h0, INIT_RAM_03 = 288'h0;
  parameter INIT_RAM_04 = 288'h0, INIT_RAM_05 = 288'h0, INIT_RAM_06 = 288'h0, INIT_RAM_07 = 288'h0;
  parameter INIT_RAM_08 = 288'h0, INIT_RAM_09 = 288'h0, INIT_RAM_0A = 288'h0, INIT_RAM_0B = 288'h0;
  parameter INIT_RAM_0C = 288'h0, INIT_RAM_0D = 288'h0, INIT_RAM_0E = 288'h0, INIT_RAM_0F = 288'h0;
  parameter INIT_RAM_10 = 288'h0, INIT_RAM_11 = 288'h0, INIT_RAM_12 = 288'h0, INIT_RAM_13 = 288'h0;
  parameter INIT_RAM_14 = 288'h0, INIT_RAM_15 = 288'h0, INIT_RAM_16 = 288'h0, INIT_RAM_17 = 288'h0;
  parameter INIT_RAM_18 = 288'h0, INIT_RAM_19 = 288'h0, INIT_RAM_1A = 288'h0, INIT_RAM_1B = 288'h0;
  parameter INIT_RAM_1C = 288'h0, INIT_RAM_1D = 288'h0, INIT_RAM_1E = 288'h0, INIT_RAM_1F = 288'h0;
  parameter INIT_RAM_20 = 288'h0, INIT_RAM_21 = 288'h0, INIT_RAM_22 = 288'h0, INIT_RAM_23 = 288'h0;
  parameter INIT_RAM_24 = 288'h0, INIT_RAM_25 = 288'h0, INIT_RAM_26 = 288'h0, INIT_RAM_27 = 288'h0;
  parameter INIT_RAM_28 = 288'h0, INIT_RAM_29 = 288'h0, INIT_RAM_2A = 288'h0, INIT_RAM_2B = 288'h0;
  parameter INIT_RAM_2C = 288'h0, INIT_RAM_2D = 288'h0, INIT_RAM_2E = 288'h0, INIT_RAM_2F = 288'h0;
  parameter INIT_RAM_30 = 288'h0, INIT_RAM_31 = 288'h0, INIT_RAM_32 = 288'h0, INIT_RAM_33 = 288'h0;
  parameter INIT_RAM_34 = 288'h0, INIT_RAM_35 = 288'h0, INIT_RAM_36 = 288'h0, INIT_RAM_37 = 288'h0;
  parameter INIT_RAM_38 = 288'h0, INIT_RAM_39 = 288'h0, INIT_RAM_3A = 288'h0, INIT_RAM_3B = 288'h0;
  parameter INIT_RAM_3C = 288'h0, INIT_RAM_3D = 288'h0, INIT_RAM_3E = 288'h0, INIT_RAM_3F = 288'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [18431:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };
  wire [35:0] do_a, do_b;
  assign DOA = do_a[17:0];
  assign DOB = do_b[17:0];

  GOWIN_BSRAM #(.CELL("DPX9B"), .PARAMS_A("BIT_WIDTH_0, READ_MODE0, WRITE_MODE0"),
                .PARAMS_B("BIT_WIDTH_1, READ_MODE1, WRITE_MODE1"), .X9(1), .MAX_WIDTH(18),
                .MAX_WRITE_MODE(1), .INIT(INIT), .RESET_MODE(RESET_MODE), .TWO_PORTS(1),
                .WIDTH_A(BIT_WIDTH_0), .READ_MODE_A(READ_MODE0), .WRITE_MODE_A(WRITE_MODE0),
                .BLK_SEL_A(BLK_SEL_0),
                .WIDTH_B(BIT_WIDTH_1), .READ_MODE_B(READ_MODE1), .WRITE_MODE_B(WRITE_MODE1),
                .BLK_SEL_B(BLK_SEL_1))
    ram (.CLKA(CLKA), .CEA(CEA), .OCEA(OCEA), .RESETA(RESETA), .WREA(WREA), .ADA(ADA),
         .DIA({18'b0, DIA}), .BLKSELA(BLKSELA), .DOA(do_a),
         .CLKB(CLKB), .CEB(CEB), .OCEB(OCEB), .RESETB(RESETB), .WREB(WREB), .ADB(ADB),
         .DIB({18'b0, DIB}), .BLKSELB(BLKSELB), .DOB(do_b));
endmodule

// Read-only: one port that only reads. It has no BLKSEL pins.
module pROM (CLK, CE, OCE, RESET, AD, DO);
  input         CLK, CE, OCE, RESET;
  input  [13:0] AD;
  output [31:0] DO;
  parameter READ_MODE = 1'b0;
  parameter BIT_WIDTH = 32;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 256'h0, INIT_RAM_01 = 256'h0, INIT_RAM_02 = 256'h0, INIT_RAM_03 = 256'h0;
  parameter INIT_RAM_04 = 256'h0, INIT_RAM_05 = 256'h0, INIT_RAM_06 = 256'h0, INIT_RAM_07 = 256'h0;
  parameter INIT_RAM_08 = 256'h0, INIT_RAM_09 = 256'h0, INIT_RAM_0A = 256'h0, INIT_RAM_0B = 256'h0;
  parameter INIT_RAM_0C = 256'h0, INIT_RAM_0D = 256'h0, INIT_RAM_0E = 256'h0, INIT_RAM_0F = 256'h0;
  parameter INIT_RAM_10 = 256'h0, INIT_RAM_11 = 256'h0, INIT_RAM_12 = 256'h0, INIT_RAM_13 = 256'h0;
  parameter INIT_RAM_14 = 256'h0, INIT_RAM_15 = 256'h0, INIT_RAM_16 = 256'h0, INIT_RAM_17 = 256'h0;
  parameter INIT_RAM_18 = 256'h0, INIT_RAM_19 = 256'h0, INIT_RAM_1A = 256'h0, INIT_RAM_1B = 256'h0;
  parameter INIT_RAM_1C = 256'h0, INIT_RAM_1D = 256'h0, INIT_RAM_1E = 256'h0, INIT_RAM_1F = 256'h0;
  parameter INIT_RAM_20 = 256'h0, INIT_RAM_21 = 256'h0, INIT_RAM_22 = 256'h0, INIT_RAM_23 = 256'h0;
  parameter INIT_RAM_24 = 256'h0, INIT_RAM_25 = 256'h0, INIT_RAM_26 = 256'h0, INIT_RAM_27 = 256'h0;
  parameter INIT_RAM_28 = 256'h0, INIT_RAM_29 = 256'h0, INIT_RAM_2A = 256'h0, INIT_RAM_2B = 256'h0;
  parameter INIT_RAM_2C = 256'h0, INIT_RAM_2D = 256'h0, INIT_RAM_2E = 256'h0, INIT_RAM_2F = 256'h0;
  parameter INIT_RAM_30 = 256'h0, INIT_RAM_31 = 256'h0, INIT_RAM_32 = 256'h0, INIT_RAM_33 = 256'h0;
  parameter INIT_RAM_34 = 256'h0, INIT_RAM_35 = 256'h0, INIT_RAM_36 = 256'h0, INIT_RAM_37 = 256'h0;
  parameter INIT_RAM_38 = 256'h0, INIT_RAM_39 = 256'h0, INIT_RAM_3A = 256'h0, INIT_RAM_3B = 256'h0;
  parameter INIT_RAM_3C = 256'h0, INIT_RAM_3D = 256'h0, INIT_RAM_3E = 256'h0, INIT_RAM_3F = 256'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [16383:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };
  wire [35:0] do_a;
  assign DO = do_a[31:0];

  GOWIN_BSRAM #(.CELL("pROM"), .PARAMS_A("BIT_WIDTH, READ_MODE"), .X9(0), .INIT(INIT),
                .RESET_MODE(RESET_MODE), .WIDTH_A(BIT_WIDTH), .READ_MODE_A(READ_MODE))
    ram (.CLKA(CLK), .CEA(CE), .OCEA(OCE), .RESETA(RESET), .WREA(1'b0), .ADA(AD),
         .DIA(36'd0), .BLKSELA(3'd0), .DOA(do_a),
         .CLKB(1'b0), .CEB(1'b0), .OCEB(1'b0), .RESETB(1'b0), .WREB(1'b0), .ADB(14'd0),
         .DIB(36'd0), .BLKSELB(3'd0), .DOB());
endmodule

module pROMX9 (CLK, CE, OCE, RESET, AD, DO);
  input         CLK, CE, OCE, RESET;
  input  [13:0] AD;
  output [35:0] DO;
  parameter READ_MODE = 1'b0;
  parameter BIT_WIDTH = 36;
  parameter RESET_MODE = "SYNC";
  parameter INIT_RAM_00 = 288'h0, INIT_RAM_01 = 288'h0, INIT_RAM_02 = 288'h0, INIT_RAM_03 = 288'h0;
  parameter INIT_RAM_04 = 288'h0, INIT_RAM_05 = 288'h0, INIT_RAM_06 = 288'h0, INIT_RAM_07 = 288'h0;
  parameter INIT_RAM_08 = 288'h0, INIT_RAM_09 = 288'h0, INIT_RAM_0A = 288'h0, INIT_RAM_0B = 288'h0;
  parameter INIT_RAM_0C = 288'h0, INIT_RAM_0D = 288'h0, INIT_RAM_0E = 288'h0, INIT_RAM_0F = 288'h0;
  parameter INIT_RAM_10 = 288'h0, INIT_RAM_11 = 288'h0, INIT_RAM_12 = 288'h0, INIT_RAM_13 = 288'h0;
  parameter INIT_RAM_14 = 288'h0, INIT_RAM_15 = 288'h0, INIT_RAM_16 = 288'h0, INIT_RAM_17 = 288'h0;
  parameter INIT_RAM_18 = 288'h0, INIT_RAM_19 = 288'h0, INIT_RAM_1A = 288'h0, INIT_RAM_1B = 288'h0;
  parameter INIT_RAM_1C = 288'h0, INIT_RAM_1D = 288'h0, INIT_RAM_1E = 288'h0, INIT_RAM_1F = 288'h0;
  parameter INIT_RAM_20 = 288'h0, INIT_RAM_21 = 288'h0, INIT_RAM_22 = 288'h0, INIT_RAM_23 = 288'h0;
  parameter INIT_RAM_24 = 288'h0, INIT_RAM_25 = 288'h0, INIT_RAM_26 = 288'h0, INIT_RAM_27 = 288'h0;
  parameter INIT_RAM_28 = 288'h0, INIT_RAM_29 = 288'h0, INIT_RAM_2A = 288'h0, INIT_RAM_2B = 288'h0;
  parameter INIT_RAM_2C = 288'h0, INIT_RAM_2D = 288'h0, INIT_RAM_2E = 288'h0, INIT_RAM_2F = 288'h0;
  parameter INIT_RAM_30 = 288'h0, INIT_RAM_31 = 288'h0, INIT_RAM_32 = 288'h0, INIT_RAM_33 = 288'h0;
  parameter INIT_RAM_34 = 288'h0, INIT_RAM_35 = 288'h0, INIT_RAM_36 = 288'h0, INIT_RAM_37 = 288'h0;
  parameter INIT_RAM_38 = 288'h0, INIT_RAM_39 = 288'h0, INIT_RAM_3A = 288'h0, INIT_RAM_3B = 288'h0;
  parameter INIT_RAM_3C = 288'h0, INIT_RAM_3D = 288'h0, INIT_RAM_3E = 288'h0, INIT_RAM_3F = 288'h0;
  // All 64 pieces in one vector, INIT_RAM_00 at bit 0 (the order yosys's brams_map.v uses)
  localparam [18431:0] INIT = {
    INIT_RAM_3F, INIT_RAM_3E, INIT_RAM_3D, INIT_RAM_3C, INIT_RAM_3B, INIT_RAM_3A, INIT_RAM_39, INIT_RAM_38,
    INIT_RAM_37, INIT_RAM_36, INIT_RAM_35, INIT_RAM_34, INIT_RAM_33, INIT_RAM_32, INIT_RAM_31, INIT_RAM_30,
    INIT_RAM_2F, INIT_RAM_2E, INIT_RAM_2D, INIT_RAM_2C, INIT_RAM_2B, INIT_RAM_2A, INIT_RAM_29, INIT_RAM_28,
    INIT_RAM_27, INIT_RAM_26, INIT_RAM_25, INIT_RAM_24, INIT_RAM_23, INIT_RAM_22, INIT_RAM_21, INIT_RAM_20,
    INIT_RAM_1F, INIT_RAM_1E, INIT_RAM_1D, INIT_RAM_1C, INIT_RAM_1B, INIT_RAM_1A, INIT_RAM_19, INIT_RAM_18,
    INIT_RAM_17, INIT_RAM_16, INIT_RAM_15, INIT_RAM_14, INIT_RAM_13, INIT_RAM_12, INIT_RAM_11, INIT_RAM_10,
    INIT_RAM_0F, INIT_RAM_0E, INIT_RAM_0D, INIT_RAM_0C, INIT_RAM_0B, INIT_RAM_0A, INIT_RAM_09, INIT_RAM_08,
    INIT_RAM_07, INIT_RAM_06, INIT_RAM_05, INIT_RAM_04, INIT_RAM_03, INIT_RAM_02, INIT_RAM_01, INIT_RAM_00
  };

  GOWIN_BSRAM #(.CELL("pROMX9"), .PARAMS_A("BIT_WIDTH, READ_MODE"), .X9(1), .INIT(INIT),
                .RESET_MODE(RESET_MODE), .WIDTH_A(BIT_WIDTH), .READ_MODE_A(READ_MODE))
    ram (.CLKA(CLK), .CEA(CE), .OCEA(OCE), .RESETA(RESET), .WREA(1'b0), .ADA(AD),
         .DIA(36'd0), .BLKSELA(3'd0), .DOA(DO),
         .CLKB(1'b0), .CEB(1'b0), .OCEB(1'b0), .RESETB(1'b0), .WREB(1'b0), .ADB(14'd0),
         .DIB(36'd0), .BLKSELB(3'd0), .DOB());
endmodule

// One block RAM with ports A and B. Port A is always used; port B only when TWO_PORTS is 1
// (SDPB, DPB), and then both ports' clock pins must be the same clock signal. A cell that never
// writes on a port ties that port's WRE low. An unused port keeps the default width, 1.
module GOWIN_BSRAM #(
  parameter CELL           = "",    // the cell's name, and each port's parameter names,
  parameter PARAMS_A       = "",    //   for error messages
  parameter PARAMS_B       = "",
  parameter X9             = 0,     // 1: 18 Kbit, 9-bit bytes; 0: 16 Kbit, 8-bit bytes
  parameter MAX_WIDTH      = 36,    // the widest port the cell has
  parameter MAX_WRITE_MODE = 2,     // 1 when the cell has no read-before-write
  parameter TWO_PORTS      = 0,
  parameter RESET_MODE     = "SYNC",
  parameter [18431:0] INIT = 0,
  parameter integer WIDTH_A = 1, READ_MODE_A = 0, WRITE_MODE_A = 0, BLK_SEL_A = 0,
  parameter integer WIDTH_B = 1, READ_MODE_B = 0, WRITE_MODE_B = 0, BLK_SEL_B = 0
) (
  input        CLKA, CEA, OCEA, RESETA, WREA,
  input [13:0] ADA,
  input [35:0] DIA,
  input [2:0]  BLKSELA,
  output [35:0] DOA,
  input        CLKB, CEB, OCEB, RESETB, WREB,
  input [13:0] ADB,
  input [35:0] DIB,
  input [2:0]  BLKSELB,
  output [35:0] DOB
);
  localparam BYTE = X9 ? 9 : 8;               // bits in a byte
  localparam SIZE = X9 ? 18432 : 16384;       // bits in the memory

  // The widths UG285 lists (§2.2), and the lowest bit of AD that a port of each uses (Table 2-2)
  function legal_width(input integer width);
    legal_width = width <= MAX_WIDTH && (X9 ? (width == 9 || width == 18 || width == 36)
                                            : (width == 1 || width == 2 || width == 4 ||
                                               width == 8 || width == 16 || width == 32));
  endfunction
  function integer lowest_ad_bit(input integer width);
    lowest_ad_bit = width >= 32 ? 5 : width >= 16 ? 4 : width >= 8 ? 3 : width >= 4 ? 2 : width >= 2 ? 1 : 0;
  endfunction
  // A 16- or 18-bit port's write enables are AD[1:0], a 32- or 36-bit port's AD[3:0], one per byte.
  // A narrower port writes its whole word.
  function [3:0] byte_enables(input integer width, input [13:0] ad);
    byte_enables = width >= 32 ? ad[3:0] : width >= 16 ? {2'b00, ad[1:0]} : 4'b0001;
  endfunction

  initial begin
    if (!legal_width(WIDTH_A) || READ_MODE_A > 1 || WRITE_MODE_A > MAX_WRITE_MODE)
      $fatal(1, "gowin_bram_sim.v: %s %m: port A (%s): width %0d, read mode %0d, write mode %0d is not a setup this block RAM supports",
             CELL, PARAMS_A, WIDTH_A, READ_MODE_A, WRITE_MODE_A);
    if (TWO_PORTS && (!legal_width(WIDTH_B) || READ_MODE_B > 1 || WRITE_MODE_B > MAX_WRITE_MODE))
      $fatal(1, "gowin_bram_sim.v: %s %m: port B (%s): width %0d, read mode %0d, write mode %0d is not a setup this block RAM supports",
             CELL, PARAMS_B, WIDTH_B, READ_MODE_B, WRITE_MODE_B);
    if (RESET_MODE != "SYNC" && RESET_MODE != "ASYNC")
      $fatal(1, "gowin_bram_sim.v: %s %m: RESET_MODE = \"%s\" is neither \"SYNC\" nor \"ASYNC\"",
             CELL, RESET_MODE);
  end

  reg [SIZE-1:0] mem;
  initial mem = INIT[SIZE-1:0];

  // ---- What each port does at this clock edge
  wire en_a = CEA && BLKSELA == BLK_SEL_A;                 // the port is on
  wire en_b = TWO_PORTS && CEB && BLKSELB == BLK_SEL_B;
  // A single-port cell (SP, SPX9) with a synchronous reset drops a write at an edge where RESET
  // is high: the word keeps its old value (seen on the board). The write happens with an
  // asynchronous reset, and in a two-port cell while the other port is reset.
  wire drop_a = !TWO_PORTS && RESET_MODE == "SYNC" && RESETA && en_a && WREA;
  wire writes_a = en_a && WREA && !drop_a;
  wire writes_b = en_b && WREB;
  localparam LANE_A = WIDTH_A >= 16 ? BYTE : WIDTH_A;      // bits per write enable
  localparam LANE_B = WIDTH_B >= 16 ? BYTE : WIDTH_B;
  wire [14:0] base_a = (ADA >> lowest_ad_bit(WIDTH_A)) * WIDTH_A;   // the word's first bit in mem
  wire [14:0] base_b = (ADB >> lowest_ad_bit(WIDTH_B)) * WIDTH_B;
  wire [3:0]  be_a = byte_enables(WIDTH_A, ADA);
  wire [3:0]  be_b = byte_enables(WIDTH_B, ADB);

  // ---- Bit by bit: which bits of its word each port writes (wr_), and which of them the other
  // port writes at the same edge too (clash_). The ports' words can differ in width.
  wire [WIDTH_A-1:0] wr_a, clash_a;
  wire [WIDTH_B-1:0] wr_b, clash_b;
  genvar i;
  for (i = 0; i < WIDTH_A; i = i + 1) begin : bits_a
    wire [15:0] at = base_a + i;                           // the bit's place in mem
    assign wr_a[i] = writes_a && be_a[i / LANE_A];
    assign clash_a[i] = writes_b && at >= base_b && at < base_b + WIDTH_B && be_b[(at - base_b) / LANE_B];
  end
  for (i = 0; i < WIDTH_B; i = i + 1) begin : bits_b
    wire [15:0] at = base_b + i;
    assign wr_b[i] = writes_b && be_b[i / LANE_B];
    assign clash_b[i] = writes_a && at >= base_a && at < base_a + WIDTH_A && be_a[(at - base_a) / LANE_A];
  end

  // ---- Writes, bit by bit. Both ports' writes happen here, on CLKA (CLKB is the same clock: see
  // the checks at the end). A bit that both ports write becomes X.
  integer k;
  always @(posedge CLKA) begin
    for (k = 0; k < WIDTH_A; k = k + 1)
      if (wr_a[k]) mem[base_a + k] <= clash_a[k] ? 1'bx : DIA[k];
    for (k = 0; k < WIDTH_B; k = k + 1)
      if (wr_b[k]) mem[base_b + k] <= clash_b[k] ? 1'bx : DIB[k];
  end

  // ---- Each port's word before and after this edge's write, as the port sees it: X in the bits
  // the other port is writing right now (UG285 §3.1 and §3.3 forbid reading those).
  wire [WIDTH_A-1:0] old_a = mem[base_a +: WIDTH_A];
  wire [WIDTH_B-1:0] old_b = mem[base_b +: WIDTH_B];
  wire [WIDTH_A-1:0] x_a = {WIDTH_A{1'bx}};
  wire [WIDTH_B-1:0] x_b = {WIDTH_B{1'bx}};
  wire [WIDTH_A-1:0] before_a = (old_a & ~clash_a) | (x_a & clash_a);
  wire [WIDTH_B-1:0] before_b = (old_b & ~clash_b) | (x_b & clash_b);
  wire [WIDTH_A-1:0] after_a = (((wr_a & DIA[WIDTH_A-1:0]) | (~wr_a & old_a)) & ~clash_a) | (x_a & clash_a);
  wire [WIDTH_B-1:0] after_b = (((wr_b & DIB[WIDTH_B-1:0]) | (~wr_b & old_b)) & ~clash_b) | (x_b & clash_b);

  // ---- Port A's output latch and output register (§3.1, §4)
  reg [WIDTH_A-1:0] latch_a = 0, out_a = 0;
  wire arst_a = RESET_MODE == "ASYNC" && RESETA;
  wire srst_a = RESET_MODE == "SYNC" && RESETA;
  always @(posedge CLKA or posedge arst_a) begin
    if (arst_a || srst_a) begin
      latch_a <= 0;
      out_a <= 0;
    end else begin
      if (en_a) begin
        if (!WREA)                  latch_a <= before_a;   // read
        else if (WRITE_MODE_A == 1) latch_a <= after_a;    // write-through
        else if (WRITE_MODE_A == 2) latch_a <= before_a;   // read-before-write
      end                                                  // (normal write: no change)
      if (OCEA) out_a <= latch_a;
    end
  end
  assign DOA[WIDTH_A-1:0] = READ_MODE_A ? out_a : latch_a;
  if (WIDTH_A < 36) assign DOA[35:WIDTH_A] = {(36 - WIDTH_A){1'bx}};

  // ---- Port B's, the same
  reg [WIDTH_B-1:0] latch_b = 0, out_b = 0;
  wire arst_b = RESET_MODE == "ASYNC" && RESETB;
  wire srst_b = RESET_MODE == "SYNC" && RESETB;
  always @(posedge CLKB or posedge arst_b) begin
    if (arst_b || srst_b) begin
      latch_b <= 0;
      out_b <= 0;
    end else begin
      if (en_b) begin
        if (!WREB)                  latch_b <= before_b;   // read
        else if (WRITE_MODE_B == 1) latch_b <= after_b;    // write-through
        else if (WRITE_MODE_B == 2) latch_b <= before_b;   // read-before-write
      end
      if (OCEB) out_b <= latch_b;
    end
  end
  assign DOB[WIDTH_B-1:0] = READ_MODE_B ? out_b : latch_b;
  if (WIDTH_B < 36) assign DOB[35:WIDTH_B] = {(36 - WIDTH_B){1'bx}};

  // ---- A dropped write (drop_a): the RTL simulation does that write, so from here on the two
  // simulations can differ. Say so the first time (not every cycle), and again at the end of the
  // simulation, with a count, so the warning isn't lost among the rest of the output.
  integer dropped_a = 0;                                   // writes dropped so far
  always @(posedge CLKA)
    if (drop_a === 1'b1) begin
      if (dropped_a == 0)
        $display("gowin_bram_sim.v: warning: %s %m: a write arrived while this block RAM's synchronous reset was high. The FPGA drops such a write, so this simulation does too (your RTL simulation performs it). Don't write the memory in a cycle when you reset the register you read it into (`if (reset) q <= 0; else q <= m[a];`). (Shown once per block RAM.)", CELL);
      dropped_a <= dropped_a + 1;
    end
  final
    if (dropped_a > 0)
      $display("gowin_bram_sim.v: warning: %s %m: %0d write(s) were dropped because they arrived during a synchronous reset (see the first warning above)", CELL, dropped_a);

  // ---- What this model doesn't cover stops the simulation. A DPB or DPX9B port writing while
  // its own RESET is high hasn't been tried on a board.
  always @(posedge CLKA)
    if (TWO_PORTS && RESETA === 1'b1 && writes_a === 1'b1)
      $fatal(1, "gowin_bram_sim.v: %s %m: RESET is high while port A writes, which this block RAM doesn't support", CELL);
  always @(posedge CLKB)
    if (RESETB === 1'b1 && writes_b === 1'b1)
      $fatal(1, "gowin_bram_sim.v: %s %m: RESETB is high while port B writes, which this block RAM doesn't support", CELL);
  // Two ports on one clock: whenever one clock pin rises, the other is high too. (So both pins
  // must be wired to the same signal, even if one port is never used.)
  if (TWO_PORTS) begin
    always @(posedge CLKA)
      if (CLKB !== 1'b1)
        $fatal(1, "gowin_bram_sim.v: %s %m: CLKA and CLKB are different clocks, which this model doesn't simulate", CELL);
    always @(posedge CLKB)
      if (CLKA !== 1'b1)
        $fatal(1, "gowin_bram_sim.v: %s %m: CLKA and CLKB are different clocks, which this model doesn't simulate", CELL);
  end
endmodule
