`timescale 1ns / 1ps
`default_nettype none

//------------------------------------------------------------------------------
// Module:      icache
// Description: Instruction cache of the core: Cache_Macro (read only) plus
//              what connects it to the fetch port of ahb_manager.
//
//   - Client side has the same contract as ahb_manager's fetch port: a request
//     is taken on req_valid && req_ready and gets one rsp_valid pulse (at the
//     earliest one cycle later). One request at a time.
//   - Code (address bits [31:29] = 000) goes through the cache. Anything else
//     goes to the bus as it is (bypass), so its bus error reaches fetch.
//   - Blocks are read as one burst; bus_req_seq marks the later beats, which
//     the manager keeps back to back.
//   - Storage besides the macro: fill_buffer, (WORDS-1)*32 bits.
//------------------------------------------------------------------------------

module icache
    import cache_pkg::*;
    import ahb_pkg::*;
#(
    parameter int TOTAL_SIZE = 192,     // in Bytes
    parameter int BLOCK_SIZE = 16,      // in Bytes
    parameter int ASSOCIATIVITY = 3
) (
    input  logic        clock,
    input  logic        reset_n,

    // client (fetch)
    input  logic        req_valid,
    output logic        req_ready,
    input  logic [31:0] req_addr,       // word aligned
    output logic        rsp_valid,
    output logic        rsp_err,
    output logic [31:0] rsp_data,

    // bus (ahb_manager fetch port)
    output logic        bus_req_valid,
    input  logic        bus_req_ready,
    output logic [31:0] bus_req_addr,
    output logic        bus_req_seq,
    output logic [2:0]  bus_req_burst,
    input  logic        bus_rsp_valid,
    input  logic        bus_rsp_err,
    input  logic [31:0] bus_rsp_data
);

localparam int ADDR_BITS = 30;  // cached addresses all have [31:30] = 00
localparam int WORDS = BLOCK_SIZE / 4;
localparam int BEAT_BITS = $clog2(WORDS);
localparam logic [2:0] BLOCK_BURST = (WORDS == 4) ? HburstIncr4 : (WORDS == 8) ? HburstIncr8 :
                                     (WORDS == 16) ? HburstIncr16 : HburstIncr;

// ---- The request being worked on ----

logic        held;
logic [31:0] r_addr;
logic        bypass_sent;

logic cacheable;
assign cacheable = (r_addr[31:29] == 3'b000);

assign req_ready = reset_n && (!held || rsp_valid);

logic bypass_valid;
assign bypass_valid = held && !cacheable && !bypass_sent;

always_ff @(posedge clock) begin
    if (!reset_n) begin
        held        <= '0;
        bypass_sent <= '0;
        r_addr      <= '0;
    end else begin
        if (rsp_valid) begin
            held        <= '0;
            bypass_sent <= '0;
        end
        if (bypass_valid && bus_req_ready) bypass_sent <= '1;
        if (req_valid && req_ready) begin
            held   <= '1;
            r_addr <= req_addr;
        end
    end
end

// ---- Cache ----

logic cache_ren, cache_ready;
logic [31:0] cache_rdata;
assign cache_ren = held && cacheable;

logic [ADDR_BITS-1:0] mem_addr;
logic [(BLOCK_SIZE*8)-1:0] mem_rdata;
logic mem_ren, mem_ready;
/* verilator lint_off UNUSEDSIGNAL */
logic [(BLOCK_SIZE*8)-1:0] mem_wdata;   // never written: the cache is read only
logic mem_wen, mem_word, flush_done;
logic [3:0] mem_wstrb;
/* verilator lint_on UNUSEDSIGNAL */

Cache_Macro #(
    .ADDR_BITS(ADDR_BITS), .TOTAL_SIZE(TOTAL_SIZE), .BLOCK_SIZE(BLOCK_SIZE),
    .ASSOCIATIVITY(ASSOCIATIVITY), .WORD_BYTES(4),
    .HIT_POLICY(WRITE_THROUGH), .MISS_POLICY(WRITE_AROUND)
) u_cache (
    .clk(clock), .rst_n(reset_n),
    .addr(r_addr[ADDR_BITS-1:0]), .wdata('0), .wstrb('0), .rdata(cache_rdata),
    .cache_ren(cache_ren), .cache_wen(1'b0), .cache_ready(cache_ready),
    .flush(1'b0), .flush_done(flush_done),
    .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata),
    .mem_wen(mem_wen), .mem_ren(mem_ren), .mem_word(mem_word), .mem_wstrb(mem_wstrb),
    .mem_ready(mem_ready)
);

// ---- Block read of the cache -> bus beats ----

logic m_active;                     // a block read is running
logic m_err;                        // a beat came back with an error: read the block again
logic [ADDR_BITS-1:0] m_addr;
logic [BEAT_BITS:0] sent, got;      // beats the bus has taken / answered

// Code never answers ERROR, but ahb_manager cancels the transfer behind a
// failed data access and answers it with an error: such a beat holds no
// instruction. The block is then read again from its first beat, once every
// beat already sent has come back.
logic beat_err;
assign beat_err = m_active && bus_rsp_valid && bus_rsp_err;

logic mem_take, mem_last;
assign mem_take = mem_ren && mem_ready;
assign mem_last = m_active && bus_rsp_valid && !bus_rsp_err && !m_err &&
                  (got == (BEAT_BITS+1)'(WORDS - 1));
assign mem_ready = !m_active || mem_last;

logic beat_valid;
assign beat_valid = m_active && !m_err && (sent != (BEAT_BITS+1)'(WORDS));

// words of the block so far (the last one comes straight from the bus)
logic [WORDS-2:0][31:0] fill_buffer;
assign mem_rdata = {bus_rsp_data, fill_buffer};

always_ff @(posedge clock) begin
    if (!reset_n) begin
        m_active <= '0;
        m_err    <= '0;
        m_addr   <= '0;
        sent     <= '0;
        got      <= '0;
    end else begin
        if (beat_valid && bus_req_ready) sent <= sent + 1'b1;
        if (m_active && bus_rsp_valid) begin
            got <= got + 1'b1;
            if (!mem_last) fill_buffer[got[BEAT_BITS-1:0]] <= bus_rsp_data;
        end
        if (beat_err) m_err <= '1;
        if (m_err && sent == got) begin       // every beat is back: start the block again
            m_err <= '0;
            sent  <= '0;
            got   <= '0;
        end
        if (mem_last) m_active <= '0;
        if (mem_take) begin
            m_active <= '1;
            m_err    <= '0;
            m_addr   <= mem_addr;
            sent     <= '0;
            got      <= '0;
        end
    end
end

// ---- Bus request: a beat of a block read, or the bypass ----

always_comb begin
    bus_req_valid = beat_valid || bypass_valid;
    bus_req_seq   = '0;
    bus_req_burst = HburstSingle;
    bus_req_addr  = r_addr;
    if (beat_valid) begin
        bus_req_addr  = {2'b00, m_addr} + {{(30-BEAT_BITS){1'b0}}, sent[BEAT_BITS-1:0], 2'b00};
        bus_req_seq   = (sent != '0);
        bus_req_burst = BLOCK_BURST;
    end
end

// ---- Response ----

logic bypass_done;
assign bypass_done = held && !cacheable && bypass_sent && bus_rsp_valid;

assign rsp_valid = cache_ready || bypass_done;
assign rsp_err   = bypass_done && bus_rsp_err;
assign rsp_data  = bypass_done ? bus_rsp_data : cache_rdata;


endmodule

`default_nettype wire
