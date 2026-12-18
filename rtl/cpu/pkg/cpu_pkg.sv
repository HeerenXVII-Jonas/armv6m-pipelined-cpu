`timescale 1ns / 1ps
`default_nettype none

// Types shared between core modules.
//
// Put types that more than one module (or a module and its testbench)
// needs here, such as an enum of ALU operations. Any file that uses
// them starts with `import cpu_pkg::*;`. Bring over your types from
// last week.
//
// cpu_core, top_level, shared_mem, and the testbench all use
// mem_transaction_t, so don't remove or change it.
//
// This file is compiled before everything in rtl/, so the types are
// defined by the time any module uses them.

package cpu_pkg;

///////////////////////////////////////////////////////////////////////
// DO NOT EDIT THIS DEFINITION

// What the core asks memory to do this cycle (shared_mem's
// mem_transaction). 2'b11 is undefined.
typedef enum logic [1:0] {
  MemNop   = 2'b00,
  MemRead  = 2'b01,
  MemWrite = 2'b10
} mem_transaction_t;
// DO NOT EDIT THIS DEFINITION
///////////////////////////////////////////////////////////////////////

// Your code goes here:

// Week 11 branch features. Each one can be turned off (1'b0) to measure what
// it adds; turned off, the core behaves exactly as it did without it.
//   EN_EARLY_BRANCH  a redirect requests its target in its own cycle, and a
//                    B<cond> is decided in ID when the flags are already
//                    known there (the instruction in EX doesn't set them);
//                    otherwise EX decides it, as before
//   EN_BTB           branch target buffer in fetch (needs EN_EARLY_BRANCH)
localparam bit EN_EARLY_BRANCH = 1'b1;
localparam bit EN_BTB          = 1'b1;

// Branch prediction sizes (storage: see btb.sv; the week 11 cap is about 512 bits)
localparam int BTB_ENTRIES  = 16;
localparam bit BTB_DIRECT   = 1'b0; // 0: fully associative; 1: direct mapped, by pc[log2(BTB_ENTRIES):1]
localparam int BTB_TAG_BITS = 10;   // tag: pc[10:1]
localparam int BTB_TGT_BITS = 14;   // target[14:1] (32 KiB); the bits above come from the branch's pc
localparam int BTB_HIST_BITS = 1;   // a B<cond>'s last outcomes kept in its entry (direction: the latest)

// ops for the alu
typedef enum logic [4:0] {
  AluAdd, AluAdc, AluSub, AluSbc, AluRsb,
  AluAnd, AluOrr, AluEor, AluBic, AluMvn, AluMov,
  AluLsl, AluLsr, AluAsr, AluRor,
  AluRev, AluRev16, AluRevsh, AluSxtb, AluSxth, AluUxtb, AluUxth,
  AluMul
} alu_op_e;

//flags, N is the top bit (same as ncvz)
typedef struct packed {
  logic negative;
  logic zero;
  logic carry;
  logic overflow;
} apsr_t;

// Does condition `cond` (B<cond>'s, A7.3) hold on flags `f`?
function automatic logic cond_holds(input logic [3:0] cond, input apsr_t f);
  case (cond)
    4'h0: return f.zero;                                  // EQ
    4'h1: return !f.zero;                                 // NE
    4'h2: return f.carry;                                 // CS/HS
    4'h3: return !f.carry;                                // CC/LO
    4'h4: return f.negative;                              // MI
    4'h5: return !f.negative;                             // PL
    4'h6: return f.overflow;                              // VS
    4'h7: return !f.overflow;                             // VC
    4'h8: return f.carry && !f.zero;                      // HI
    4'h9: return !f.carry || f.zero;                      // LS
    4'ha: return f.negative == f.overflow;                // GE
    4'hb: return f.negative != f.overflow;                // LT
    4'hc: return !f.zero && (f.negative == f.overflow);   // GT
    4'hd: return f.zero || (f.negative != f.overflow);    // LE
    4'he: return 1'b1;                                    // AL
    default: return 1'b0;
  endcase
endfunction

// decoder types. moved here from decoder_pkg.sv bc the justfile only compiels cpu_pkg
typedef enum logic [4:0] {
  A_MOV_A, A_MOV_B, A_ADD, A_SUB, A_ADC, A_SBC, A_RSB,
  A_AND, A_EOR, A_ORR, A_BIC, A_MVN,
  A_LSL, A_LSR, A_ASR, A_ROR,
  A_REV, A_REV16, A_REVSH, A_SXTB, A_SXTH, A_UXTB, A_UXTH,
  A_MUL
} dec_alu_e;

typedef enum logic [1:0] {BR_NONE, BR_COND, BR_IMM, BR_REG} dec_branch_e;

typedef enum logic [2:0] {SYS_NONE, SYS_SVC, SYS_CPS, SYS_MRS, SYS_MSR, SYS_ISB} dec_sys_e;

typedef struct packed {
  logic valid, illegal, halt, fault;
  logic [2:0] bytes; // 2 or 4
  dec_alu_e alu;
  logic [3:0] ra, rb, rd;
  logic use_ra, use_rb, reg_we, b_imm;
  logic pc_align;  // register 15 on A reads Align(PC+4, 4) (ADR, LDR literal); else PC+4
  logic [31:0] imm;
  logic [3:0] flags_mask; // NZCV ,1 means update
  logic mem_read, mem_write, load_signed;
  logic [1:0] mem_size;
  dec_branch_e branch;
  logic [3:0] cond;
  logic pred_taken; // B<cond> only: fetch already went to its target (set by cpu_core, not the decoder)
  logic link;  // write lr
  // Multi-transfer command for PUSH/POP/LDM/STM (feeds load_store_unit's multi_* ports)
  logic        multi;             // 1 = this instruction is a multi-transfer command
  logic        multi_is_load;     // POP/LDM
  logic        multi_is_push;     // PUSH only
  logic        multi_is_stack;    // PUSH/POP
  logic [3:0]  multi_base_reg;    // 13 for PUSH/POP, Rn for LDM/STM
  logic [15:0] multi_reg_list;    // bit r = register r; PUSH's extra bit -> bit 14 (LR), POP's -> bit 15 (PC)
  // Two-step register-offset store (STR/STRH/STRB Rt,[Rn,Rm]): the register file has only two read ports.
  logic        st2;               // 1 = do it in two steps: (1) address = ra + rb, (2) store rt's value at it
  logic [3:0]  rt;                // store data register, read in step 2
  dec_sys_e    sys_op;
  logic [7:0]  sysm;
} decode_t;


// ID/EX pipeline register contents (used by id_ex_reg.sv)
typedef struct packed {
  logic        valid;
  logic [31:0] pc;
  decode_t     dec;
  logic [31:0] read_a_data;
  logic [31:0] read_b_data;
} id_ex_t;

// Decoder op -> ALU op. A_MOV_A (MOVS Rd, Rm) is an LSL by 0: the decoder
// supplies imm = 0 on B, so the ALU passes A and leaves C alone.
function automatic alu_op_e dec_to_alu(dec_alu_e op);
  case (op)
    A_MOV_A: return AluLsl;
    A_MOV_B: return AluMov;
    A_ADD:   return AluAdd;
    A_SUB:   return AluSub;
    A_ADC:   return AluAdc;
    A_SBC:   return AluSbc;
    A_RSB:   return AluRsb;
    A_AND:   return AluAnd;
    A_EOR:   return AluEor;
    A_ORR:   return AluOrr;
    A_BIC:   return AluBic;
    A_MVN:   return AluMvn;
    A_LSL:   return AluLsl;
    A_LSR:   return AluLsr;
    A_ASR:   return AluAsr;
    A_ROR:   return AluRor;
    A_REV:   return AluRev;
    A_REV16: return AluRev16;
    A_REVSH: return AluRevsh;
    A_SXTB:  return AluSxtb;
    A_SXTH:  return AluSxth;
    A_UXTB:  return AluUxtb;
    A_MUL:   return AluMul;
    default: return AluUxth;
  endcase
endfunction

// Diagram order: mem_ctl = {mem_we_size[1:0], size[1:0], load_signed}
//                wb_ctl  = {rd[3:0], reg_we, wb_sel[1:0]}
typedef struct packed {
  logic [31:0] pc; // issuing instruction, retained by LSU for precise fault reporting
  logic [31:0] result;
  logic [31:0] store_data;
  logic [4:0] mem_ctl;
  logic [6:0] wb_ctl;
  // PUSH/POP/LDM/STM command for the LSU's multi-transfer unit (result holds the base value)
  logic        multi;
  logic        multi_is_load, multi_is_push, multi_is_stack;
  logic [3:0]  multi_base_reg;
  logic [15:0] multi_reg_list;
} ex_mem_t;

typedef struct packed {
  logic [31:0] result;
  logic [31:0] rdata;
  logic [4:0] mem_ctl;
  logic [6:0] wb_ctl;
} mem_wb_t;

endpackage : cpu_pkg
