`timescale 1ns / 1ps
`default_nettype none

module flags_forwarding
  import cpu_pkg::*;
(
  input  apsr_t      apsr_committed,
  input  apsr_t      flags_MEM, flags_WB,
  input  logic [3:0] flags_mask_MEM, flags_mask_WB,
  output apsr_t      apsr_EX,
  output apsr_t      apsr_commit
);
  // Masks are in NZCV order and must be zero for invalid stages.
  assign apsr_commit = (apsr_committed & ~flags_mask_WB) |
                       (flags_WB & flags_mask_WB);

  // The younger MEM instruction takes priority only for the bits it writes.
  assign apsr_EX = (apsr_commit & ~flags_mask_MEM) |
                   (flags_MEM & flags_mask_MEM);
endmodule

`default_nettype wire
