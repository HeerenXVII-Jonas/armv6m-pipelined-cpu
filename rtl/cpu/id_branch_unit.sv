`timescale 1ns/1ps
`default_nettype none

// Branch redirect decided in ID. B and BL always jump and their target is
// pc + 4 + imm, so fetch can be redirected here instead of waiting for EX.
// EX still sees them (BL writes LR there) but branch_unit does not redirect again.
//
// EN_EARLY_BRANCH: a B<cond> is decided here too when its flags are already
// known. The flags register is written as an instruction leaves EX, so the
// flags in it now are the ones the B<cond> will see, unless the instruction
// in EX sets flags (flags_busy). Then EX decides it, as before (the week 11
// rule exempts a B<cond> right after an instruction that sets the flags).
//
// EN_BTB: fetch may already have gone on at a predicted target (pred_IF,
// pred_target_IF). Here every such guess is checked as far as decode can:
//   - B, BL: the target must be the right one, else redirect to it
//   - B<cond> with known flags: decided here; redirect if fetch went the wrong way
//   - B<cond> with flags not known yet: a right target stays, and EX checks
//     the direction; a wrong one is undone (back to the next instruction)
//   - anything else (a partial-tag hit on another instruction): undone
//
// pred_taken_ID tells EX whether fetch, after this instruction, is on the
// branch's taken path (at the right target). EX evaluates a B<cond> again with the same flags and redirects
// only if that disagrees (branch_unit).
module id_branch_unit
  import cpu_pkg::*;
(
  input  logic        valid_ID,
  input  decode_t     dec_ID,
  input  logic [31:0] pc_ID,
  input  logic        front_stall,       // instruction in ID is not leaving this cycle
  input  logic        branch_taken_EX,   // an older branch redirects from EX: it wins and flushes ID
  input  apsr_t       flags,             // the flags register
  input  logic        flags_busy,        // the instruction in EX may change the flags
  input  logic        pred_IF,           // fetch predicted this instruction taken and went on at
  input  logic [BTB_TGT_BITS:1] pred_target_IF,   // {pc_ID's upper bits, these} (btb.sv)
  output logic        branch_taken_ID,
  output logic [31:0] branch_target_ID,
  output logic        pred_taken_ID      // after this instruction, fetch is on its taken path
);

  logic [31:0] target, fall;
  logic        is_imm, is_cond, known, pred_ok;
  logic        want, to_taken;     // ID wants to redirect fetch, to the target (1) or the next instruction (0)

  assign target  = (pc_ID + 32'd4 + dec_ID.imm) & 32'hFFFF_FFFE;
  assign fall    = pc_ID + {29'b0, dec_ID.bytes};
  assign is_imm  = (dec_ID.branch == BR_IMM);
  assign is_cond = (dec_ID.branch == BR_COND);
  assign known   = EN_EARLY_BRANCH && !flags_busy;
  // fetch's target was {pc_ID[31:BTB_TGT_BITS+1], pred_target_IF, 0}: right if
  // its low bits match and the real target has the same upper bits as pc_ID
  assign pred_ok = pred_IF && (is_imm || is_cond) &&
                   (pred_target_IF == target[BTB_TGT_BITS:1]) &&
                   (target[31:BTB_TGT_BITS+1] == pc_ID[31:BTB_TGT_BITS+1]);

  always_comb begin
    want     = 1'b0;
    to_taken = 1'b0;
    if (is_imm) begin                       // always taken
      want     = !pred_ok;
      to_taken = 1'b1;
    end else if (is_cond && known) begin    // decided here
      if (cond_holds(dec_ID.cond, flags)) begin
        want     = !pred_ok;
        to_taken = 1'b1;
      end else begin
        want     = pred_IF;                 // fetch went to a target: come back
        to_taken = 1'b0;
      end
    end else if (pred_IF && !pred_ok) begin // a guess that can't be right: undo it
      want     = 1'b1;
      to_taken = 1'b0;
    end
  end

  assign branch_target_ID = to_taken ? target : fall;

  // The branch leaves ID in the same cycle (!front_stall) as the redirect.
  assign branch_taken_ID  = valid_ID && dec_ID.valid && !dec_ID.illegal && !dec_ID.halt &&
                            want && !front_stall && !branch_taken_EX;

  assign pred_taken_ID    = branch_taken_ID ? to_taken : pred_ok;

endmodule

`default_nettype wire
