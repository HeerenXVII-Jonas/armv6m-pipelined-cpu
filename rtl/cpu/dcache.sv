`timescale 1ns / 1ps
`default_nettype none

//------------------------------------------------------------------------------
// Module:      dcache
// Description: Data cache of the core: Cache_Macro plus what connects it to
//              the data port of ahb_manager.
//
// Usage / notes:
//   - Client side has the same contract as ahb_manager's data port: a request
//     is taken on req_valid && req_ready, and gets one rsp_valid pulse (at the
//     earliest one cycle later). One request at a time.
//   - Code and SRAM (address bits [31:30] = 00) go through the cache. Anything
//     else, and stores to Code, go to the bus as they are (bypass).
//   - Blocks are read and written as one INCR burst.
//   - flush: hold until flush_done (all dirty blocks are in memory).
//   - Storage besides the macro: fill_buffer, (WORDS-1)*32 bits, and the
//     write buffer, WB_DEPTH x 48 bits.
//   - Write buffer: a store to SRAM that misses is answered at once and goes
//     to memory later (write_buffer.sv). Loads that hit and fills go first. A
//     fill of a block with a buffered word waits until it is written. Bypass
//     accesses (devices, Code stores) and flush_done wait until it's empty.
//   - Early restart: a load that misses is answered when its word arrives in
//     the fill. The next access still waits for the rest of the line.
//
// Cache_Macro is written by Peter von Grundherr. This wrapper, which fits it
// to the architecture of our core, was done with the help of Claude.
//------------------------------------------------------------------------------

module dcache
    import cache_pkg::*;
    import ahb_pkg::*;
#(
    parameter int TOTAL_SIZE = 224,     // in Bytes
    parameter int BLOCK_SIZE = 16,      // in Bytes: 16, 32 or 64
    parameter int ASSOCIATIVITY = 7,
    parameter hit_t HIT_POLICY = WRITE_BACK,
    parameter miss_t MISS_POLICY = WRITE_AROUND,
    parameter int WB_DEPTH = 3          // write buffer entries
) (
    input logic clock,
    input logic reset_n,

    // client (exception_mem_port)
    input logic req_valid,
    output logic req_ready,
    input logic [31:0] req_addr,
    input logic req_write,
    input logic [1:0] req_size,
    input logic [31:0] req_wdata,   // in byte lanes
    output logic rsp_valid,
    output logic rsp_err,
    output logic [31:0] rsp_data,

    // flush
    input logic flush,
    output logic flush_done,

    // no store is waiting in the write buffer
    output logic wb_empty,

    // bus (ahb_manager data port)
    output logic bus_req_valid,
    input logic bus_req_ready,
    output logic [31:0] bus_req_addr,
    output logic bus_req_write,
    output logic [1:0] bus_req_size,
    output logic [31:0] bus_req_wdata,
    output logic bus_req_seq,
    output logic [2:0] bus_req_burst,
    input logic bus_rsp_valid,
    input logic bus_rsp_err,
    input logic [31:0] bus_rsp_data
);

localparam int ADDR_BITS = 30;  // cached addresses all have [31:30] = 00
localparam int WORDS = BLOCK_SIZE / 4;
localparam int BEAT_BITS = $clog2(WORDS);
localparam logic [2:0] BLOCK_BURST = (WORDS == 4) ? HburstIncr4 : (WORDS == 8) ? HburstIncr8 :
                                     (WORDS == 16) ? HburstIncr16 : HburstIncr;

// ---- The request being worked on ----

logic held;
logic [31:0] r_addr, r_wdata;
logic r_write;
logic [1:0] r_size;
logic bypass_sent;  // bypass: the bus has taken the request

logic cacheable;
assign cacheable = (r_addr[31:30] == 2'b00) && !(r_write && !r_addr[29]);

logic request_finished;
assign req_ready = reset_n && (!held || request_finished);

// devices must see every older store, so a bypass waits for the write buffer
logic bypass_valid;
assign bypass_valid = held && !cacheable && !bypass_sent && wb_empty;

// Stores that may be buffered: the 16 KiB of SRAM. Memory never answers ERROR
// there, which matters because a buffered store is already done for the core.
localparam int WB_ADDR_BITS = 12;   // word address in SRAM
logic bufferable;
assign bufferable = r_addr[31:WB_ADDR_BITS+2] == 18'h08000;     // 0x2000_0000

always_ff @(posedge clock) begin
    if (!reset_n) begin
        held <= '0;
        bypass_sent <= '0;
        r_addr <= '0;
        r_wdata <= '0;
        r_write <= '0;
        r_size <= '0;
    end else begin
        if (request_finished) begin
            held <= '0;
            bypass_sent <= '0;
        end
        if (bypass_valid && bus_req_ready) bypass_sent <= '1;
        if (req_valid && req_ready) begin
            held <= '1;
            r_addr <= req_addr;
            r_wdata <= req_wdata;
            r_write <= req_write;
            r_size <= req_size;
        end
    end
end

// ---- Cache ----

logic [3:0] wstrb;
always_comb begin
    case (r_size)
        2'b00:   wstrb = 4'b0001 << r_addr[1:0];
        2'b01:   wstrb = r_addr[1] ? 4'b1100 : 4'b0011;
        default: wstrb = 4'b1111;
    endcase
end

logic cache_ren, cache_wen, cache_ready;
logic [31:0] cache_rdata;
assign cache_ren = held && cacheable && !r_write;
assign cache_wen = held && cacheable && r_write;

logic [ADDR_BITS-1:0] mem_addr;
logic [(BLOCK_SIZE*8)-1:0] mem_wdata, mem_rdata;
logic mem_wen, mem_ren, mem_word, mem_ready;
/* verilator lint_off UNUSEDSIGNAL */
logic [3:0] mem_wstrb;  // a word write uses the held request's size and address
/* verilator lint_on UNUSEDSIGNAL */

logic cache_flush_done;
assign flush_done = cache_flush_done && wb_empty;

Cache_Macro #(
    .ADDR_BITS(ADDR_BITS), .TOTAL_SIZE(TOTAL_SIZE), .BLOCK_SIZE(BLOCK_SIZE),
    .ASSOCIATIVITY(ASSOCIATIVITY), .WORD_BYTES(4),
    .HIT_POLICY(HIT_POLICY), .MISS_POLICY(MISS_POLICY)
) u_cache (
    .clk(clock), .rst_n(reset_n),
    .addr(r_addr[ADDR_BITS-1:0]), .wdata(r_wdata), .wstrb(wstrb), .rdata(cache_rdata),
    .cache_ren(cache_ren), .cache_wen(cache_wen), .cache_ready(cache_ready),
    .flush(flush && !held), .flush_done(cache_flush_done),
    .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata),
    .mem_wen(mem_wen), .mem_ren(mem_ren), .mem_word(mem_word), .mem_wstrb(mem_wstrb),
    .mem_ready(mem_ready)
);

// ---- Memory request of the cache -> bus beats ----

logic m_active;                 // a memory request is running
logic m_write, m_word;
logic [ADDR_BITS-1:0] m_addr;
logic [BEAT_BITS:0] sent, got;  // beats the bus has taken / answered
logic [BEAT_BITS:0] beats;
assign beats = m_word ? (BEAT_BITS+1)'(1) : (BEAT_BITS+1)'(WORDS);

// bus responses that aren't the write buffer's
logic drain_pending, own_rsp_valid;
assign own_rsp_valid = bus_rsp_valid && !drain_pending;

// A word write of the cache (a store that missed) goes into the write buffer
// if it may. posted: the held store has done so.
logic wb_full, wb_push, posted;
logic answered_early;   // the held request has had its rsp_valid
assign posted = answered_early && r_write;
assign wb_push = mem_wen && mem_word && bufferable && mem_ready;

logic mem_take, mem_last;
assign mem_take = (mem_ren || mem_wen) && mem_ready && !wb_push;
assign mem_last = m_active && own_rsp_valid && (got == beats - 1'b1);
// registered terms only: the tag compare must not get into mem_ready
assign mem_ready = posted || ((!m_active || mem_last) && !(cache_wen && bufferable && wb_full));

// A fill of a block that has a word in the write buffer holds its first beat
// until that word is written. Compared with m_addr, a register, so the check
// is not on the hit path. (A load hit can't have a buffered word: a store
// that misses allocates nothing, and the fill that would is held here.)
logic wb_match, fill_blocked;
assign fill_blocked = m_active && !m_write && (sent == '0) && wb_match &&
                      (m_addr[ADDR_BITS-1:WB_ADDR_BITS+2] == 16'h8000);

logic beat_valid;
assign beat_valid = m_active && (sent != beats) && !fill_blocked;

// words of a block read so far (the last one comes straight from the bus)
logic [WORDS-2:0][31:0] fill_buffer;
assign mem_rdata = {bus_rsp_data, fill_buffer};

always_ff @(posedge clock) begin
    if (!reset_n) begin
        m_active <= '0;
        m_write <= '0;
        m_word <= '0;
        m_addr <= '0;
        sent <= '0;
        got <= '0;
    end else begin
        if (beat_valid && bus_req_ready) sent <= sent + 1'b1;
        if (m_active && own_rsp_valid) begin
            got <= got + 1'b1;
            if (!m_write && !mem_last) fill_buffer[got[BEAT_BITS-1:0]] <= bus_rsp_data;
        end
        if (mem_last) m_active <= '0;
        if (mem_take) begin
            m_active <= '1;
            m_write <= mem_wen;
            m_word <= mem_word;
            m_addr <= mem_addr;
            sent <= '0;
            got <= '0;
        end
    end
end

// ---- Write buffer ----
// It gets the bus when nothing else is outstanding and nothing more urgent is
// about to need it: not while a load is being looked up (it may miss), unless
// that load's fill is waiting for the buffer.

logic wb_bus_free;
assign wb_bus_free = m_active ? fill_blocked : !cache_ren;

logic wb_drain_valid;
logic [WB_ADDR_BITS+1:0] wb_drain_addr;
logic [1:0] wb_drain_size;
logic [31:0] wb_drain_data;

write_buffer #(
    .DEPTH(WB_DEPTH), .ADDR_BITS(WB_ADDR_BITS), .BLOCK_WORD_BITS(BEAT_BITS)
) u_write_buffer (
    .clock(clock), .reset_n(reset_n),
    .push(wb_push), .push_addr(r_addr[WB_ADDR_BITS+1:2]), .push_data(r_wdata), .push_strb(wstrb),
    .full(wb_full), .empty(wb_empty),
    .query_block(m_addr[WB_ADDR_BITS+1:BEAT_BITS+2]), .query_match(wb_match),
    .bus_free(wb_bus_free),
    .drain_valid(wb_drain_valid), .drain_ready(bus_req_ready),
    .drain_addr(wb_drain_addr), .drain_size(wb_drain_size), .drain_data(wb_drain_data),
    .drain_pending(drain_pending), .drain_done(bus_rsp_valid && drain_pending)
);

// ---- Early restart ----
// The request stays held until the fill is done: Cache_Macro still needs its
// address, and the next access has to wait for the line.

logic filling_line;
assign filling_line = m_active && !m_write;

logic [BEAT_BITS-1:0] wanted_word;
assign wanted_word = r_addr[2 +: BEAT_BITS];

logic wanted_word_arrives;
assign wanted_word_arrives = filling_line && own_rsp_valid && (got[BEAT_BITS-1:0] == wanted_word);

logic answer_early;
assign answer_early = cache_ren && !answered_early && wanted_word_arrives;

always_ff @(posedge clock) begin
    if (!reset_n || request_finished) answered_early <= '0;
    else if (answer_early || wb_push) answered_early <= '1;
end

// ---- Bus request: a beat of the cache, or the bypass ----

always_comb begin
    bus_req_valid = beat_valid || bypass_valid || wb_drain_valid;
    bus_req_seq = '0;
    bus_req_burst = HburstSingle;
    if (beat_valid && m_word) begin
        // one word of a store: as the client asked for it
        bus_req_addr = r_addr;
        bus_req_write = '1;
        bus_req_size = r_size;
        bus_req_wdata = r_wdata;
    end else if (beat_valid) begin
        bus_req_addr = {2'b00, m_addr} + {{(30-BEAT_BITS){1'b0}}, sent[BEAT_BITS-1:0], 2'b00};
        bus_req_write = m_write;
        bus_req_size = 2'b10;
        bus_req_wdata = mem_wdata[32*sent[BEAT_BITS-1:0] +: 32];
        bus_req_seq = (sent != '0);
        bus_req_burst = BLOCK_BURST;
    end else if (wb_drain_valid) begin
        bus_req_addr = {18'h08000, wb_drain_addr};
        bus_req_write = '1;
        bus_req_size = wb_drain_size;
        bus_req_wdata = wb_drain_data;
    end else begin
        bus_req_addr = r_addr;
        bus_req_write = r_write;
        bus_req_size = r_size;
        bus_req_wdata = r_wdata;
    end
end

// ---- Response ----

logic bypass_done;
assign bypass_done = held && !cacheable && bypass_sent && own_rsp_valid;

assign request_finished = cache_ready || bypass_done;

logic answer_from_bus, answer_from_cache;
assign answer_from_bus = bypass_done || answer_early;
assign answer_from_cache = cache_ready && !answered_early;

// a buffered store is answered as it goes in (a write has no data or error)
assign rsp_valid = answer_from_bus || answer_from_cache || wb_push;
assign rsp_err = answer_from_bus && bus_rsp_err;
assign rsp_data = answer_from_bus ? bus_rsp_data : cache_rdata;

endmodule

`default_nettype wire
