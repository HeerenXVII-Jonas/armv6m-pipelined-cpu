`timescale 1ns / 1ps
`default_nettype none

// Branch target buffer: B, BL and B<cond> that have been taken, by the
// address of the branch. Fetch looks up the instruction it is about to send
// to decode (pc); on a hit predicted taken it requests the target in the same
// cycle, so the target follows the branch with no bubble.
//
// Fully associative, BTB_ENTRIES entries, so any BTB_ENTRIES branches of a
// loop fit whatever their addresses. A new branch takes an empty entry, or
// else one not recently used (NRU): every entry has a used bit, set when its
// branch executes; when all are set, all but that one are cleared. So a
// branch that keeps running isn't pushed out by ones that ran once. An entry:
//   valid    (flip-flop)
//   tag      pc[BTB_TAG_BITS:1] of the branch (flip-flops: every entry's is
//            compared at once)
//   target   [BTB_TGT_BITS:1] (the bits above are taken from the branch's own
//            pc; a target elsewhere is caught in decode)
//   cond     the branch is a B<cond>
//   hist     its last BTB_HIST_BITS outcomes (hist[0] the latest; 1 = taken)
// target, cond and hist are a plain memory, read at the entry whose tag
// matched (written on the clock, read without one, no reset), so synthesis
// puts them in the FPGA's LUT RAM. Only an entry that is valid is ever used,
// and a valid entry has always been written.
// Storage: BTB_ENTRIES * (1 + BTB_TAG_BITS + BTB_TGT_BITS + 1 + BTB_HIST_BITS)
// bits, plus a used bit (flip-flop) each: 16 * (1 + 10 + 14 + 1 + 1 + 1) = 448.
//
// A taken branch without an entry gets one, with hist = taken, taken (so it
// is predicted taken from its first taken execution on). Every later outcome
// of a branch with an entry is shifted into its hist. A partial tag can hit
// on the wrong instruction: decode checks every prediction and undoes a
// wrong one.
module btb
  import cpu_pkg::*;
(
  input  logic        clock,
  input  logic        reset_n,

  // lookup (fetch)
  input  logic [31:0] lookup_pc,
  output logic        hit,
  output logic [31:0] target,
  output logic        is_cond,
  output logic [BTB_HIST_BITS-1:0] hist,   // the branch's last outcomes

  // update (a B, BL or B<cond> leaving execute)
  input  logic        upd_valid,
  input  logic [31:0] upd_pc,
  input  logic        upd_taken,
  input  logic [31:0] upd_target,
  input  logic        upd_is_cond
);

  localparam int PTR_BITS  = (BTB_ENTRIES > 1) ? $clog2(BTB_ENTRIES) : 1;
  localparam int H         = BTB_HIST_BITS;
  localparam int DATA_BITS = BTB_TGT_BITS + 1 + H;      // {cond, hist[H-1:0], target}

  logic                    valid [BTB_ENTRIES];
  logic [BTB_TAG_BITS-1:0] tag   [BTB_ENTRIES];
  logic [DATA_BITS-1:0]    data  [BTB_ENTRIES];          // no reset: LUT RAM
  logic [BTB_ENTRIES-1:0]  used;                         // NRU
  logic [PTR_BITS-1:0]     nru_victim;                   // first empty entry, else first not used

  function automatic logic [BTB_TAG_BITS-1:0] tag_of(input logic [31:0] pc);
    return pc[BTB_TAG_BITS:1];
  endfunction

  // BTB_DIRECT: the one entry a branch at pc can use
  function automatic logic [PTR_BITS-1:0] slot_of(input logic [31:0] pc);
    return pc[PTR_BITS:1];
  endfunction

  // the entry whose tag matches pc (at most one: a branch gets an entry only
  // if it has none), and whether there is one
  function automatic logic [PTR_BITS:0] find(input logic [31:0] pc);
    logic [PTR_BITS:0] r;
    r = '0;
    if (BTB_DIRECT) begin
      if (valid[slot_of(pc)] && tag[slot_of(pc)] == tag_of(pc)) r = {1'b1, slot_of(pc)};
    end else begin
      for (int i = 0; i < BTB_ENTRIES; i++)
        if (valid[i] && tag[i] == tag_of(pc)) r = {1'b1, PTR_BITS'(i)};
    end
    return r;
  endfunction

  always_comb begin
    nru_victim = '0;
    for (int i = BTB_ENTRIES - 1; i >= 0; i--)
      if (!used[i]) nru_victim = PTR_BITS'(i);
    for (int i = BTB_ENTRIES - 1; i >= 0; i--)
      if (!valid[i]) nru_victim = PTR_BITS'(i);
  end

  // where a new branch goes: its slot (BTB_DIRECT), or the NRU choice
  logic [PTR_BITS-1:0] victim;
  assign victim = BTB_DIRECT ? slot_of(upd_pc) : nru_victim;

  // ---- lookup ----
  logic [PTR_BITS:0]    lfind;
  logic [DATA_BITS-1:0] ldata;

  assign lfind   = find(lookup_pc);
  assign ldata   = data[lfind[PTR_BITS-1:0]];
  assign hit     = lfind[PTR_BITS];
  assign is_cond = ldata[DATA_BITS-1];
  assign hist    = ldata[DATA_BITS-2 -: H];
  assign target  = {lookup_pc[31:BTB_TGT_BITS+1], ldata[BTB_TGT_BITS-1:0], 1'b0};

  // ---- update ----
  logic [PTR_BITS:0]    ufind;
  logic [DATA_BITS-1:0] udata;          // the matching entry's data, before this update
  logic                 we;
  logic [PTR_BITS-1:0]  waddr;
  logic [DATA_BITS-1:0] wdata;
  logic [H-1:0]         uhist;          // the matching entry's history
  logic [H-1:0]         nhist;          // ... with this outcome shifted in
  assign uhist = udata[DATA_BITS-2 -: H];
  assign nhist = H'({uhist, upd_taken});

  assign ufind = find(upd_pc);
  assign udata = data[ufind[PTR_BITS-1:0]];

  always_comb begin
    we    = 1'b0;
    waddr = ufind[PTR_BITS-1:0];
    wdata = udata;
    if (upd_valid) begin
      if (ufind[PTR_BITS]) begin        // has an entry: shift in the outcome
        we    = 1'b1;
        wdata = {udata[DATA_BITS-1], nhist,
                 upd_taken ? upd_target[BTB_TGT_BITS:1] : udata[BTB_TGT_BITS-1:0]};
      end else if (upd_taken) begin     // new: replace the victim
        we    = 1'b1;
        waddr = victim;
        wdata = {upd_is_cond, {H{1'b1}}, upd_target[BTB_TGT_BITS:1]};
      end
    end
  end

  always_ff @(posedge clock) begin
    if (we) data[waddr] <= wdata;
  end

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      for (int i = 0; i < BTB_ENTRIES; i++) valid[i] <= 1'b0;
    end else if (upd_valid && !ufind[PTR_BITS] && upd_taken) begin
      valid[victim] <= 1'b1;
      tag[victim]   <= tag_of(upd_pc);
    end
  end

  // NRU: the entry a branch leaving execute uses (its own, or the one it gets)
  logic [BTB_ENTRIES-1:0] touch;
  assign touch = we ? (BTB_ENTRIES'(1) << waddr) : '0;
  always_ff @(posedge clock) begin
    if (!reset_n)
      used <= '0;
    else if (we)
      used <= ((used | touch) == '1) ? touch : (used | touch);
  end

endmodule

`default_nettype wire
