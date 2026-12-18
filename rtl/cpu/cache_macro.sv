`timescale 1ns / 1ps
`default_nettype none

//------------------------------------------------------------------------------
// Module:      Cache_Macro
// Description: Parameterised cache with LRU replacement.
//
// Usage / notes:
//   - Client: hold addr/wdata/wstrb/cache_ren/cache_wen until cache_ready.
//     Hits answer in the same cycle.
//   - Memory: a request is taken when mem_ready is high and must be latched
//     by the memory side (except mem_wdata of a block write, which stays
//     valid until done). mem_ready then goes low for >= 1 cycle; high again
//     means done (mem_rdata valid).
//   - Flush: hold flush (no ren/wen) until flush_done. Only for WRITE_BACK.
//   - Reset: synchronous, active low. Clears valid, dirty and LRU history.
//   - Sizes must be powers of 2.
//
// Author:      Peter von Grundherr
// Created:     2026-12-06
//------------------------------------------------------------------------------

module Cache_Macro
    import cache_pkg::*;
#(
    parameter int ADDR_BITS, // in bits
    parameter int TOTAL_SIZE, // in Bytes
    parameter int BLOCK_SIZE, // in Bytes
    parameter int ASSOCIATIVITY, // 1 for direct mapped, 2 for 2-way etc.
    parameter int WORD_BYTES, // number of bytes per word
    parameter hit_t HIT_POLICY,
    parameter miss_t MISS_POLICY

) (
    input logic clk,
    input logic rst_n,

    // client
    input logic [ADDR_BITS-1:0] addr,
    input logic [(WORD_BYTES*8)-1:0] wdata,
    input logic [WORD_BYTES-1:0] wstrb, // byte enables for wdata
    output logic [(WORD_BYTES*8)-1:0] rdata,
    input logic cache_ren,
    input logic cache_wen,
    output logic cache_ready,

    // flush
    input logic flush,
    output logic flush_done,

    // memory
    output logic [ADDR_BITS-1:0] mem_addr,
    output logic [(BLOCK_SIZE*8)-1:0] mem_wdata,
    input logic [(BLOCK_SIZE*8)-1:0] mem_rdata,
    output logic mem_wen,
    output logic mem_ren,
    output logic mem_word, // 1: write one word (low bits of mem_wdata), 0: whole block
    output logic [WORD_BYTES-1:0] mem_wstrb, // byte enables, only with mem_word
    input logic mem_ready
);

// ---- Sizes ----

localparam NUM_SETS = TOTAL_SIZE / (BLOCK_SIZE * ASSOCIATIVITY);
localparam WORD_BITS = WORD_BYTES * 8; // bits per word
localparam WORDS_PER_BLOCK = BLOCK_SIZE / WORD_BYTES;
localparam BYTE_BITS = $clog2(WORD_BYTES); // byte in word
localparam OFFSET_BITS = $clog2(WORDS_PER_BLOCK); // word in block
localparam INDEX_BITS = $clog2(NUM_SETS);
localparam TAG_BITS = ADDR_BITS - INDEX_BITS - OFFSET_BITS - BYTE_BITS;  //num bits for tag
localparam BLOCK_BITS = (ASSOCIATIVITY > 1) ? $clog2(ASSOCIATIVITY) : 1; // bits to describe each block
localparam HISTORY_LEN = (ASSOCIATIVITY > 1) ? ASSOCIATIVITY-1 : 1; // entries in block_history

// ---- Storage ----

// one entry = one block, word 0 in the low bits
(* ram_style = "logic" *) logic [WORDS_PER_BLOCK-1:0][WORD_BITS-1:0] data_array [NUM_SETS] [ASSOCIATIVITY];
(* ram_style = "logic" *) logic [TAG_BITS-1:0] data_tag [NUM_SETS] [ASSOCIATIVITY]; // store tag of data
logic data_valid [NUM_SETS] [ASSOCIATIVITY]; // store 1 bit to determine whether content is valid or not
logic data_dirty [NUM_SETS] [ASSOCIATIVITY]; // store 1 if data is dirty, otherwise 0; will not be used if HIT_POLICY is not write-back

// most recently used blocks per set, entry 0 = newest. The block not in the list is the LRU
logic [HISTORY_LEN-1:0][BLOCK_BITS-1:0] block_history [NUM_SETS];

// ---- Address of the request ----

// addr = {tag, index, offset, byte}
logic [OFFSET_BITS-1:0] offset;
assign offset = addr[BYTE_BITS +: OFFSET_BITS];
logic [INDEX_BITS-1:0] index;
assign index = addr[(BYTE_BITS+OFFSET_BITS) +: INDEX_BITS];
logic [TAG_BITS-1: 0] tag;
assign tag = addr[(BYTE_BITS+OFFSET_BITS+INDEX_BITS) +: TAG_BITS];

logic [ADDR_BITS-1:0] block_base;
assign block_base = {tag, index, {(OFFSET_BITS+BYTE_BITS){1'b0}}};
logic [ADDR_BITS-1:0] word_base;
assign word_base = {tag, index, offset, {BYTE_BITS{1'b0}}};

// ---- Lookup ----

logic cache_hit;
logic [BLOCK_BITS-1:0] block_addr; // block that hit
always_comb begin : Hit_or_Miss
    logic [ASSOCIATIVITY-1:0] block_hit;
    block_addr = '0;
    for (int i = 0; i< ASSOCIATIVITY; i++) begin
        block_hit[i] = (data_tag[index][i] == tag) && data_valid[index][i];
        if (block_hit[i]) block_addr = (BLOCK_BITS)'(i);
    end
    cache_hit = |block_hit;
end

// word a store hit writes: wdata where wstrb is set, the old bytes elsewhere
logic [WORD_BITS-1:0] store_word;
always_comb begin : Merge_Store
    store_word = data_array[index][block_addr][offset];
    for (int i = 0; i < WORD_BYTES; i++) begin
        if (wstrb[i]) store_word[8*i +: 8] = wdata[8*i +: 8];
    end
end

// store goes to memory as one word (write through hit, write around miss)
logic store_to_mem;
assign store_to_mem = cache_wen && (cache_hit ? (HIT_POLICY == WRITE_THROUGH) : (MISS_POLICY == WRITE_AROUND));

// ---- Controller state ----
// IDLE: hits, starts memory requests. READ: miss (write back, then fill).
// WRITE: word store to memory. FLUSH: dirty block to memory.
typedef enum logic[1:0] { IDLE, READ, WRITE, FLUSH } state_t;
state_t current_state, next_state;
logic current_write_dirty, next_write_dirty; // READ is still writing the old dirty block back

logic writeback_done, fill_done;
assign writeback_done = (current_state == READ) &&  current_write_dirty && mem_ready;
assign fill_done      = (current_state == READ) && ~current_write_dirty && mem_ready;

always_ff @( posedge clk ) begin : State_Registers
    if (rst_n == '0) begin
        current_state <= IDLE;
        current_write_dirty <= '0;
    end else begin
        current_state <= next_state;
        current_write_dirty <= next_write_dirty;
    end
end

// ---- Replacement ----

// block to replace: the one missing from the history
function automatic logic [BLOCK_BITS-1:0] lru_block (input logic [HISTORY_LEN-1:0][BLOCK_BITS-1:0] history);
    logic [ASSOCIATIVITY-1:0] recent;
    recent = '0;
    for (int i = 0; i < HISTORY_LEN; i++)
        for (int b = 0; b < ASSOCIATIVITY; b++)
            if (history[i] == (BLOCK_BITS)'(b)) recent[b] = 1'b1;
    lru_block = '0;
    for (int b = ASSOCIATIVITY-1; b >= 0; b--)
        if (!recent[b]) lru_block = (BLOCK_BITS)'(b);
endfunction

logic [BLOCK_BITS-1:0] victim;
assign victim = lru_block(block_history[index]);

logic victim_dirty;
assign victim_dirty = (HIT_POLICY == WRITE_BACK) && data_valid[index][victim] && data_dirty[index][victim];

// block used this cycle (hit or fill) moves to the front of the history
logic touch;
logic [BLOCK_BITS-1:0] touch_block;
assign touch = fill_done || (current_state == IDLE && cache_hit && (cache_ren || cache_wen));
assign touch_block = fill_done ? victim : block_addr;

logic [HISTORY_LEN-1:0][BLOCK_BITS-1:0] next_history;
always_comb begin : Update_History
    logic found; // past the old position of touch_block
    found = '0;
    next_history = block_history[index];
    next_history[0] = touch_block;
    for (int i = 1; i < HISTORY_LEN; i++) begin
        if (block_history[index][i-1] == touch_block) found = '1;
        next_history[i] = found ? block_history[index][i] : block_history[index][i-1];
    end
end

// ---- Flush ----

// first valid dirty block
logic any_dirty;
logic [INDEX_BITS-1:0] flush_index;
logic [BLOCK_BITS-1:0] flush_block;
always_comb begin : Find_Dirty
    any_dirty = '0;
    flush_index = '0;
    flush_block = '0;
    for (int s = NUM_SETS-1; s >= 0; s--) begin
        for (int b = ASSOCIATIVITY-1; b >= 0; b--) begin
            if (data_valid[s][b] && data_dirty[s][b]) begin
                any_dirty = '1;
                flush_index = (INDEX_BITS)'(s);
                flush_block = (BLOCK_BITS)'(b);
            end
        end
    end
end

// ---- Storage updates ----

always_ff @( posedge clk ) begin : Storage_Registers
    if (rst_n == '0) begin
        for (int s = 0; s < NUM_SETS; s++) begin
            block_history[s] <= '0;
            for (int b = 0; b < ASSOCIATIVITY; b++) begin
                data_valid[s][b] <= '0;
                data_dirty[s][b] <= '0;
            end
        end

    end else begin
        //old block written back
        if (writeback_done) begin
            data_dirty[index][victim] <= '0;
        end

        //flushed block written
        if (current_state == FLUSH && mem_ready) begin
            data_dirty[flush_index][flush_block] <= '0;
        end

        //fill
        if (fill_done) begin
            data_array[index][victim] <= mem_rdata;
            data_tag[index][victim]   <= tag;
            data_valid[index][victim] <= '1;
            data_dirty[index][victim] <= '0;
        end

        if (touch) begin
            block_history[index] <= next_history;
        end

        //store hit (write through: together with memory)
        if(current_state == IDLE && cache_wen && cache_hit && (HIT_POLICY == WRITE_BACK || mem_ready)) begin
            data_array[index][block_addr][offset] <= store_word;
            if (HIT_POLICY == WRITE_BACK)
                data_dirty[index][block_addr] <= '1;
        end
    end
end

// ---- Controller ----

always_comb begin : Controller
    next_state = current_state;
    next_write_dirty = current_write_dirty;
    cache_ready = '0;
    flush_done = '0;

    mem_wen = '0;
    mem_ren = '0;
    mem_word = '0;
    mem_wstrb = '0;
    mem_addr = '0;
    mem_wdata = '0;
    rdata = '0;

    case (current_state)
        IDLE: begin
            if (~cache_ren && ~cache_wen) begin
                //no request: flush can run
                if (flush) begin
                    if (any_dirty) begin
                        mem_wen   = '1;
                        mem_addr  = {data_tag[flush_index][flush_block], flush_index, {(OFFSET_BITS+BYTE_BITS){1'b0}}};
                        mem_wdata = data_array[flush_index][flush_block];
                        if (mem_ready) next_state = FLUSH;
                    end else begin
                        flush_done = '1;
                    end
                end
            end
            else if (store_to_mem) begin
                mem_wen   = '1;
                mem_word  = '1;
                mem_wstrb = wstrb;
                mem_addr  = word_base;
                mem_wdata = (BLOCK_SIZE*8)'(wdata);
                if (mem_ready) next_state = WRITE;
            end
            else if (cache_hit) begin
                rdata = data_array[index][block_addr][offset];
                if (cache_ren || cache_wen) cache_ready = '1;
            end
            else if (cache_ren || (cache_wen && MISS_POLICY == WRITE_ALLOCATE)) begin
                //miss: fetch the block
                if (victim_dirty) begin
                    //need to write dirty block back first
                    mem_wen   = '1;
                    mem_addr  = {data_tag[index][victim], index, {(OFFSET_BITS+BYTE_BITS){1'b0}}}; // start of the old block
                    mem_wdata = data_array[index][victim];
                    if (mem_ready) begin
                        next_state = READ;
                        next_write_dirty = '1;
                    end
                end else begin
                    mem_ren  = '1;
                    mem_addr = block_base;
                    if (mem_ready) next_state = READ;
                end
            end
        end
        READ: begin
            //keep the old block on mem_wdata until it is written
            if (current_write_dirty) mem_wdata = data_array[index][victim];

            if (writeback_done) begin
                //old block written, fetch the new one
                mem_ren  = '1;
                mem_addr = block_base;
                next_write_dirty = '0;
            end
            else if (fill_done) begin
                //block stored, next cycle is a hit
                next_state = IDLE;
            end
        end
        WRITE: begin
            if (mem_ready) begin
                cache_ready = '1;
                next_state = IDLE;
            end
        end
        FLUSH: begin
            mem_wdata = data_array[flush_index][flush_block];
            if (mem_ready) next_state = IDLE;
        end
        default: ;
    endcase

end

endmodule

`default_nettype wire
