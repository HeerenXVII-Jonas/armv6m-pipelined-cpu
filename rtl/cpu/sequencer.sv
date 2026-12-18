`timescale 1ns/1ps
`default_nettype none

// Note: DO NOT USE THIS FILE. 
// Originally I assumed that the decoder to ID/EX stage would require an additional state machine sequencer to deal with push, pop, ldm, stm
// instructions. I had claude write me starter code to understand what would be required to perform micro operations as the SP would move around in the stack. 
// Then I learned how the FSM would work and wrote an incorrect version of the current FSM to bounce from each idle state to a memory access state depending on 
// whether the instruction was a push/stm or pop/ldm. 

// However this sequencer is no longer necessary since the load store unit deals with those instructions. 


// multi instruction sequencer to deal with PUSH/POP/LDM/STM instructions since those are multi-register instructions:
// It sits in ID between the decoder and the ID/EX register. Normal instructions pass straight through
// (dec_out = dec_in). A PUSH/POP/LDM/STM is expanded into one single-access micro-op per register
// (an ordinary LDR/STR [base, #4k]) plus one final micro-op that updates SP / the base register.
//   PUSH T1 A6.7.50: 1011 010 M list      POP T1 A6.7.49: 1011 110 P list
//   STM  T1 A6.7.58: 1100 0 Rn list       LDM T1 A6.7.25: 1100 1 Rn list

// note to self: POP {Pc} counts as a taken branch because it returns from a function. 
    // POP {lr} saves a return address that a function call did in lr, at the start of the function. 
    // At the end of the function, POP {pc} loads the saved address straight into the PC, jumping back to the caller. 


module sequencer (
    input  logic        clk, rst_n,

    // from ID
    input  logic [15:0] h,          // first halfword of the instruction in ID (instruction_ID[15:0])
    input  logic        valid_ID,   // instruction in ID is real (not a bubble)
    input  cpu_pkg::decode_t dec_in,// what the decoder produced (used for everything that isn't multi)
    input  logic        flush,      // branch_taken: abandon any sequence in progress
    input  logic        stall_in,   // downstream stall (id_ex_hold): do not advance to the next micro-op

    // to ID/EX and the rest of the pipeline
    output cpu_pkg::decode_t dec_out, // micro-op (or dec_in when not sequencing); also feed to hazard unit
    output logic        seq_busy,     // hold IF/ID: instruction must stay in ID this cycle
    output logic        seq_issuing   // a micro-op is being sent to ID/EX this cycle (even while seq_busy)
);

    import cpu_pkg::*;

    // based on the halfword, find out which multi reg instruction I'm doing: 
    

    logic is_push, is_pop, is_stm, is_ldm, is_multi;
    assign is_push  = (h[15:9] == 7'b1011_010);
    assign is_pop   = (h[15:9] == 7'b1011_110);
    assign is_stm   = (h[15:11] == 5'b11000);
    assign is_ldm   = (h[15:11] == 5'b11001);
    assign is_multi = valid_ID && (is_push || is_pop || is_stm || is_ldm);  // boolean variable to hold the fact that I'm doing a multi reg instruction

    logic is_store, is_load;                // direction of the memory micro-ops
    assign is_store = is_push || is_stm;    // we have ldm and stm, which one are we doing
    assign is_load  = is_pop  || is_ldm;

    
    // Register List and Base Register
    logic [8:0] full_list;                  // [7:0] = r0-r7, [8] = extra: LR for PUSH, PC for POP
    logic [3:0] base_reg;                   // SP (13) for PUSH/POP, Rn = h[10:8] for LDM/STM
    logic       base_in_list;               // LDM only: if Rn is in the list there is no writeback

    assign full_list    = {(is_push & h[8]) | (is_pop & h[8]), h[7:0]};
    assign base_reg     = (is_push || is_pop) ? 4'd13 : {1'b0, h[10:8]};
    assign base_in_list = is_ldm && h[h[10:8]];

    // ---------------------------------------------------------------
    // Sequencer state (flops)
    // ---------------------------------------------------------------
    // CHANGED: S_UPDATE removed. The base-register update is now the FIRST micro-op (issued in S_IDLE),
    // so a POP that loads PC can end with the PC load: its branch flushes the sequencer, and an update
    // issued after it would be flushed too. Memory micro-ops then use offsets from the UPDATED base.
    typedef enum logic {S_IDLE, S_MEM} seq_state_e;
    seq_state_e  state, state_next;

    logic [8:0]  pending;                   // registers still to transfer (bit cleared as each is issued)
    logic [8:0]  pending_next;
    logic [3:0]  offset_words;              // k: how many registers already issued -> imm = 4*k
    logic [3:0]  offset_words_next;
    logic [3:0]  total_words;               // n: popcount of the whole list -> base update = 4*n

    // ---------------------------------------------------------------
    // Combinational helpers
    // ---------------------------------------------------------------
    logic [8:0]  cur_list;                  // list to work from: full_list on the first cycle, pending after
    logic [3:0]  cur_reg;                   // lowest-numbered register still pending (0-7, 8 = LR/PC)
    logic        cur_valid;                 // at least one register left in cur_list
    logic        last_mem_op;               // cur_reg is the final register in the list

    assign cur_list = (state == S_IDLE) ? full_list : pending;

    always_comb begin
        cur_reg   = 4'd0;
        cur_valid = 1'b0;
        for (int i = 8; i >= 0; i--) begin  // iterate high->low so the lowest set bit wins
            if (cur_list[i]) begin
                cur_reg   = 4'(i);
                cur_valid = 1'b1;
            end
        end
    end

    assign last_mem_op = cur_valid && ((cur_list & ~(9'b1 << cur_reg)) == 9'b0);

    always_comb begin                       // popcount of the whole list
        total_words = '0;
        for (int i = 0; i < 9; i++) total_words = total_words + 4'(full_list[i]);
    end

    // ---------------------------------------------------------------
    // What to issue this cycle
    // ---------------------------------------------------------------
    logic        active;                    // a multi-register instruction is in ID: a micro-op goes out every cycle
    logic        has_update;                // LDM with Rn in its list has no base update (the loaded value wins)
    logic        emit_update;               // this cycle issues the base update (first micro-op)
    logic        final_uop;                 // this cycle issues the last micro-op of the instruction
    logic        advance;                   // the micro-op issued this cycle is accepted downstream
    logic [3:0]  reg_num;                   // architectural register for cur_reg: 8 -> LR (PUSH) or PC (POP)
    logic [31:0] n_bytes, k_bytes, upd_imm, mem_off;

    assign active      = is_multi;
    assign has_update  = !base_in_list;
    assign emit_update = active && (state == S_IDLE) && has_update;
    assign final_uop   = active && (emit_update ? (full_list == 9'b0) : last_mem_op);
    assign advance     = active && !stall_in;   // stall_in must be pipeline_control's front_stall (includes ld_use_stall)
    assign reg_num     = (cur_reg == 4'd8) ? (is_push ? 4'd14 : 4'd15) : cur_reg;

    assign n_bytes = {26'b0, total_words, 2'b0};
    assign k_bytes = {26'b0, offset_words, 2'b0};
    assign upd_imm = is_push ? (32'd0 - n_bytes) : n_bytes;                          // PUSH moves SP down
    assign mem_off = k_bytes + ((!is_push && has_update) ? (32'd0 - n_bytes) : 32'd0); // up-moving bases are already +4n

    // Micro-op generation. Everything is an ordinary one-access instruction the rest of the pipe already runs.
    always_comb begin
        dec_out = dec_in;                   // not multi: pass the decoder's output straight through
        if (active) begin
            dec_out         = '0;
            dec_out.valid   = 1'b1;
            dec_out.bytes   = dec_in.bytes;
            dec_out.cond    = 4'he;         // always execute
            dec_out.alu     = A_ADD;
            dec_out.ra      = base_reg;
            dec_out.use_ra  = 1'b1;
            dec_out.b_imm   = 1'b1;
            if (emit_update) begin          // ADD base, base, #+-4n  (no flags)
                dec_out.rd     = base_reg;
                dec_out.reg_we = 1'b1;
                dec_out.imm    = upd_imm;
            end else begin                  // LDR/STR reg, [base, #off]
                dec_out.imm      = mem_off;
                dec_out.mem_size = 2'b10;
                if (is_store) begin
                    dec_out.mem_write = 1'b1;
                    dec_out.rb        = reg_num;   // store data
                    dec_out.use_rb    = 1'b1;
                end else begin
                    dec_out.mem_read = 1'b1;
                    dec_out.reg_we   = 1'b1;
                    dec_out.rd       = reg_num;    // reg_num == 15 is POP's PC load: see TODO below
                end
            end
        end
    end

    // Hold IF/ID until the last micro-op is accepted. seq_issuing: drive id_ex valid from this, not from !seq_busy.
    assign seq_issuing = active;
    assign seq_busy    = active && !(final_uop && !stall_in);

    // Next state (only moves when the micro-op is accepted)
    always_comb begin
        state_next        = state;
        pending_next      = pending;
        offset_words_next = offset_words;
        if (advance) begin
            if (final_uop) begin                          // done: back to idle, clear counters
                state_next        = S_IDLE;
                pending_next      = '0;
                offset_words_next = '0;
            end else if (emit_update) begin               // update issued: memory micro-ops start next cycle
                state_next        = S_MEM;
                pending_next      = full_list;
                offset_words_next = '0;
            end else begin                                // one register issued
                state_next        = S_MEM;
                pending_next      = cur_list & ~(9'b1 << cur_reg);
                offset_words_next = offset_words + 4'd1;
            end
        end
    end

    // CHANGED: real flop block (old one wrote to inputs, had inverted reset, and never updated state)
    always_ff @(posedge clk) begin
        if (!rst_n || flush) begin
            state        <= S_IDLE;
            pending      <= '0;
            offset_words <= '0;
        end else begin
            state        <= state_next;
            pending      <= pending_next;
            offset_words <= offset_words_next;
        end
    end

endmodule

`default_nettype wire
