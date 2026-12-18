`timescale 1ns / 1ps
`default_nettype none

//------------------------------------------------------------------------------
// Module:      write_buffer
// Description: FIFO of stores that missed the data cache, written to SRAM
//              while the core goes on.
//
// Usage / notes:
//   - An entry is one word: word address, data and byte strobes. A slot with
//     no strobes is free, so there are no valid bits and no count.
//   - push: only when !full. A store to the same word as the newest entry is
//     merged into it, unless that entry is on its way to the bus. Only the
//     newest: merging into an older one could reorder two stores to a word.
//   - Drain: one transfer at a time. AHB has no byte strobes, so an entry goes
//     out as the largest aligned pieces of its strobes (0111 = half + byte).
//   - drain_pending: the next data response of the bus is the drain's.
//     bus_free must only be high when no other data transfer is outstanding.
//   - Only for addresses that can't get a bus ERROR: the store has already
//     been answered.
//   - Storage: DEPTH x (ADDR_BITS + 36) bits.
//
// write_buffer was primarily written by Brendon Chang. 
//------------------------------------------------------------------------------

module write_buffer #(
    parameter int DEPTH = 3,        // at least 2
    parameter int ADDR_BITS = 12,   // word address
    parameter int BLOCK_WORD_BITS = 2
) (
    input logic clock,
    input logic reset_n,

    // stores in
    input logic push,
    input logic [ADDR_BITS-1:0] push_addr,
    input logic [31:0] push_data,   // in byte lanes
    input logic [3:0] push_strb,
    output logic full,
    output logic empty,

    // is a word of this block still buffered?
    input logic [ADDR_BITS-BLOCK_WORD_BITS-1:0] query_block,
    output logic query_match,

    // drain
    input logic bus_free,
    output logic drain_valid,
    input logic drain_ready,
    output logic [ADDR_BITS+1:0] drain_addr,    // byte address
    output logic [1:0] drain_size,
    output logic [31:0] drain_data,
    output logic drain_pending,
    input logic drain_done          // its response (only while drain_pending)
);

localparam int PTR_BITS = $clog2(DEPTH);

logic [ADDR_BITS-1:0] addr_q [DEPTH];
logic [31:0] data_q [DEPTH];
logic [3:0] strb_q [DEPTH];
logic [PTR_BITS-1:0] head, tail;    // oldest entry, next free slot

function automatic logic [PTR_BITS-1:0] next_ptr(input logic [PTR_BITS-1:0] p);
    next_ptr = (p == PTR_BITS'(DEPTH-1)) ? '0 : p + 1'b1;
endfunction

logic [PTR_BITS-1:0] newest;
assign newest = (tail == '0) ? PTR_BITS'(DEPTH-1) : tail - 1'b1;

assign full = |strb_q[tail];
assign empty = ~|strb_q[head];

always_comb begin
    query_match = '0;
    for (int i = 0; i < DEPTH; i++)
        if (|strb_q[i] && addr_q[i][ADDR_BITS-1:BLOCK_WORD_BITS] == query_block) query_match = '1;
end

// ---- The next transfer: a piece of the oldest entry ----

logic [3:0] s, piece;
logic [1:0] low;
assign s = strb_q[head];

always_comb begin
    if (s == 4'b1111)        begin drain_size = 2'b10; low = 2'd0; piece = 4'b1111; end
    else if (s[1:0] == 2'b11) begin drain_size = 2'b01; low = 2'd0; piece = 4'b0011; end
    else if (s[0])            begin drain_size = 2'b00; low = 2'd0; piece = 4'b0001; end
    else if (s[1])            begin drain_size = 2'b00; low = 2'd1; piece = 4'b0010; end
    else if (s[3:2] == 2'b11) begin drain_size = 2'b01; low = 2'd2; piece = 4'b1100; end
    else if (s[2])            begin drain_size = 2'b00; low = 2'd2; piece = 4'b0100; end
    else                      begin drain_size = 2'b00; low = 2'd3; piece = 4'b1000; end
end

assign drain_addr = {addr_q[head], low};
assign drain_data = data_q[head];
assign drain_valid = !empty && !drain_pending && bus_free;

// ---- Updates ----

// the oldest entry must not change once its transfer is offered to the bus
logic merge;
assign merge = |strb_q[newest] && (addr_q[newest] == push_addr) &&
               !(newest == head && (drain_valid || drain_pending));

logic [PTR_BITS-1:0] slot;
assign slot = merge ? newest : tail;

always_ff @(posedge clock) begin
    if (!reset_n) begin
        head <= '0;
        tail <= '0;
        drain_pending <= '0;
        for (int i = 0; i < DEPTH; i++) strb_q[i] <= '0;
    end else begin
        if (drain_valid && drain_ready) drain_pending <= '1;
        if (drain_done) begin
            drain_pending <= '0;
            strb_q[head] <= s & ~piece;
            if ((s & ~piece) == '0) head <= next_ptr(head);
        end
        if (push) begin
            strb_q[slot] <= merge ? (strb_q[slot] | push_strb) : push_strb;
            if (!merge) tail <= next_ptr(tail);
        end
    end
end

always_ff @(posedge clock) begin
    if (push) begin
        addr_q[slot] <= push_addr;
        for (int i = 0; i < 4; i++)
            if (push_strb[i]) data_q[slot][8*i +: 8] <= push_data[8*i +: 8];
    end
end

endmodule

`default_nettype wire
