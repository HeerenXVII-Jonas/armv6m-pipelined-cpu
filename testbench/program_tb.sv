`timescale 1ns / 1ps
`default_nettype none

// Runs one test program on the whole core (top_level), and records what it
// did. It doesn't decide whether the program passed: comparing the output
// against the expected files is a separate step (see `just check-program`).
//
// Usage (see `just test-program`):
//
//   vvp program_tb +TEST=<dir>/<name> [+MAX_CYCLES=<n>] [+RUNS=<n>]
//
// where <dir> is a test_programs/<group>/NN_<name>/ directory holding:
//
//   <name>.imem        the program, one instruction per line, with its
//                      assembly in a comment. It's loaded into memory's
//                      Code region.
//
// sometimes, what SRAM holds when the program starts (otherwise SRAM
// starts out unknown: X in Icarus, random values in Verilator):
//
//   <name>.before.dmem the data, in the same format as .after.dmem
//
// and, sometimes, the expected output for `just check-program`:
//
//   <name>.pcs         expected PC of each instruction that reaches
//                      execute, in order, from the first to the halt
//   <name>.after.dmem  expected SRAM contents once the program halts
//   <name>.results.dmem  expected bytes of SRAM (e.g. a program's result
//                      words) once it halts; other bytes may hold anything
//   <name>.bus         expected loads and stores on the bus, in order
//   <name>.led_on      when the LEDs must first turn on (see .leds)
//   <name>.state       expected trace and machine state, every cycle
//                      (only checked with DUMP_STATE, below)
//
// and, for a program that raises the external interrupts IRQ0 and IRQ2
// (top_level's irq0 and irq2 inputs; IRQ1 is the cycle counter's):
//
//   <name>.irqs        when to raise them, one event per line (lines
//                      that start with `//`, and blank lines, are
//                      skipped; no comments at the ends of lines):
//
//     irq<N> at pc <address> [nth <k>] [delay <d>] [for <cycles> | until pc <address>]
//
//   The event happens when pc (the instruction in execute), or pc2 (the
//   second one, when there are two), reaches the address for the k-th
//   time (default 1; an instruction held in execute for several cycles
//   reaches it once). The line goes to 1 d cycles
//   after that (default 0: the next cycle), and stays 1 for that many
//   cycles (default 1, a pulse), or until pc reaches the `until`
//   address. Events are independent; each line is the OR of its events.
//
// and, only for a program that needs memory sizes other than the default
// 32 KiB of Code and 16 KiB of SRAM:
//
//   <name>.mem_sizes   the memory sizes it needs, in bytes, one per line,
//                      named as program_tb's parameters (below), e.g.
//                      `CODE_SIZE=4096`
//
// Memory sizes are fixed when the simulator is built, not when it runs,
// so `just test-program` reads <name>.mem_sizes and builds program_tb
// with those sizes (iverilog's -P flag sets program_tb's parameters,
// which it passes down to ahb_mem through top_level).
//
// The test runs until the core asserts `halt`, or until MAX_CYCLES
// (default 10000000) pass without one, and stops at the end of that cycle.
// A core asserts halt only once every load and store before the halt has
// finished its data phase, and, with a cache, every line it changed is
// back in memory (website), so nothing is left that the program needs:
// the last data phase ends in the halt cycle at the latest.
// With RUNS (default 1) above 1, each halt but the last resets the core
// and the peripherals (not memory) and runs the program again, as a real
// system does when reset; the trace marks each reset with a line that
// says `reset`. It writes these files, for this run, to the current
// directory (build/sim/, under `just`):
//
//   <name>.trace       one line per cycle; see print_trace
//   <name>.after.dmem  every byte of SRAM written (or loaded); see dump_dmem
//   <name>.bus         every transfer on the bus, fetches too; see the
//                      bus monitor
//   <name>.leds        every write to the LEDs; see the LED monitor
//   <name>.counter     every access to the cycle counter; see the
//                      counter monitor, after the LED monitor
//
// (So don't run it from the test program's own directory: it would
// overwrite the expected files.)
//
// Every cycle, it also prints that cycle's trace line. For each rise of an
// external interrupt line (irq0, the counter's irq, irq2), it prints
//
//   IRQ_LATENCY irq<N> <cycles>
//
// the cycles from the first cycle the line is 1 to the first cycle pc (or
// pc2) is that interrupt's handler (its vector, from the vector table).
//
// When execute holds two instructions, pc is the older and pc2 the
// younger; pc2 is 32'hFFFF_FFFF whenever execute holds fewer than two.
// pc2 must never be valid while pc is empty (32'hFFFF_FFFF): that's
// reported as an error in the cycle it happens, and the run fails.
//
// This testbench only uses top_level's ports, the wires between the
// parts of top_level (the bus, the APB), and memory's contents, so it
// works with any core and any cycle_counter. Registers and flags are
// inside the core, and each core names them differently, so they aren't
// part of the output. (To see yours while debugging, see the example in
// the main loop below.)
//
// When DUMP_STATE is defined, it also prints the registers and flags every
// cycle, and writes the trace and them to
//
//   <name>.state       the trace, plus the machine state, every cycle
//
// That needs a `dump_state` module (testbench/dump_state.sv), with a task
// print_state(fd) that looks inside the core by name. The starter code
// doesn't include one.

module program_tb #(
  // Memory sizes in bytes (see <name>.mem_sizes, above)
  parameter int CODE_SIZE = 32768,
  parameter int SRAM_SIZE = 16384
);

  logic clock;
  logic reset_n;
  logic halt;
  logic [31:0] pc;
  logic [31:0] pc2;
  logic [5:0] leds;
  // The external interrupts this testbench drives (see .irqs, above)
  logic irq0 = 0;
  logic irq2 = 0;

  top_level #(
      .CODE_SIZE(CODE_SIZE),
      .SRAM_SIZE(SRAM_SIZE)
  ) dut (
      .clock  (clock),
      .reset_n(reset_n),
      .halt   (halt),
      .pc     (pc),
      .pc2    (pc2),
      .leds   (leds),
      .irq0   (irq0),
      .irq2   (irq2)
  );

  // Clock generation
  initial clock = 0;
  always #5 clock = ~clock;

  // Output files
  int trace_fd;
  int dmem_fd;
  int bus_fd;
  int leds_fd;
  int counter_fd;
`ifdef DUMP_STATE
  int state_fd;
  dump_state state ();
`endif

  // Monitors write to their files only while this is set: from reset to
  // the end of the run.
  bit recording = 0;

  // Which bytes of SRAM have been written (by the bus monitor, below) or
  // loaded from a .before.dmem: the bytes the .after.dmem lists. Kept here
  // rather than read off memory as "not X", so the .after.dmem is the same
  // in a simulator that has no X (Verilator, whose memory starts at 0 or
  // at random values).
  bit sram_written [0:SRAM_SIZE-1];

  // ------------------------------------------------------------------
  // The bus monitor
  // ------------------------------------------------------------------

  // A transfer's address phase ends at a rising edge with htrans NONSEQ
  // (or SEQ) and hready high; its data phase is the cycles after, up to
  // and including the next with hready high. The monitor remembers the
  // address phase until its data phase ends.
  logic        dp_active;    // a data phase is in progress
  logic        dp_write;
  logic [31:0] dp_addr;
  logic  [2:0] dp_size;
  logic        dp_data;      // a load or store (hprot[0]), not a fetch

  // The `.bus` file is what you'd see watching the bus: every transfer,
  // in the order its data phase ends, one line each, with its kind of
  // memory: normal (Code and SRAM) or device (the peripherals,
  // 0x4000_0000 up). Fetches (hprot[0] clear) are `fetch`, loads `read`,
  // stores `write`. E.g.
  //
  //   fetch addr=00000010 (normal) size=4
  //   write addr=20000004 (normal) size=1 data=5a
  //   read  addr=20000004 (normal) size=4
  //   read  addr=40002000 (device) size=4
  //
  // with the size in bytes, and a write's data (2, 4, or 8 hex digits, by
  // size) taken from the byte lanes its address picks. check-program
  // checks the stores and device loads; fetches and normal loads are
  // there to help debugging (website). A cache's line fills and write-backs
  // show up as fetches, loads and stores, one line per beat.
  function automatic string memory_kind(logic [31:0] addr);
    return addr >= 32'h4000_0000 ? "device" : "normal";
  endfunction

  function automatic string lanes(logic [31:0] data, logic [1:0] addr, logic [2:0] size);
    case (size)
      3'b000: begin
        case (addr)
          2'd0:    return $sformatf("%h", data[7:0]);
          2'd1:    return $sformatf("%h", data[15:8]);
          2'd2:    return $sformatf("%h", data[23:16]);
          default: return $sformatf("%h", data[31:24]);
        endcase
      end
      3'b001:  return addr[1] ? $sformatf("%h", data[31:16]) : $sformatf("%h", data[15:0]);
      default: return $sformatf("%h", data);
    endcase
  endfunction

  always @(posedge clock) begin
    if (!reset_n) begin
      dp_active <= 0;
    end else if (dut.hready === 1) begin
      if (dp_active && dp_write && dp_addr >= 32'h2000_0000 &&
          dp_addr - 32'h2000_0000 < SRAM_SIZE) begin
        for (int k = 0; k < (1 << dp_size); k++) begin
          sram_written[dp_addr - 32'h2000_0000 + k] = 1;
        end
      end
      if (dp_active && recording) begin
        if (dp_data && dp_write) begin
          $fdisplay(bus_fd, "write addr=%h (%s) size=%0d data=%s", dp_addr, memory_kind(dp_addr),
                    1 << dp_size, lanes(dut.hwdata, dp_addr[1:0], dp_size));
        end else if (dp_data) begin
          $fdisplay(bus_fd, "read  addr=%h (%s) size=%0d", dp_addr, memory_kind(dp_addr),
                    1 << dp_size);
        end else begin
          $fdisplay(bus_fd, "fetch addr=%h (%s) size=%0d", dp_addr, memory_kind(dp_addr),
                    1 << dp_size);
        end
      end
      dp_active <= (dut.htrans[1] === 1);
      dp_write  <= dut.hwrite;
      dp_addr   <= dut.haddr;
      dp_size   <= dut.hsize;
      dp_data   <= (dut.hprot[0] === 1);
    end
  end

  // ------------------------------------------------------------------
  // The LED monitor
  // ------------------------------------------------------------------

  // COUNT, as the cycle counter's spec defines it (website): 0 in the
  // first cycle after reset, one more every cycle, and 0 in the cycle
  // after a write to CLEAR (0x4000_2004) finishes its access cycle. This
  // follows the APB wires, not the counter, so it's the same whatever
  // the counter does.
  logic [31:0] count;

  always @(posedge clock) begin
    if (!reset_n) begin
      count <= 0;
    end else if (dut.psel_counter && dut.penable && dut.pwrite && dut.paddr == 12'h004) begin
      count <= 0;
    end else begin
      count <= count + 1;
    end
  end

  // The `.leds` file lists every write to the LEDs (0x4000_1000), with
  // COUNT in its access cycle, e.g.
  //
  //   write 00000001 COUNT=1003
  always @(posedge clock) begin
    if (reset_n && recording && dut.psel_led && dut.penable && dut.pwrite && dut.pready_led) begin
      $fdisplay(leds_fd, "write %h COUNT=%0d", dut.pwdata, count);
    end
  end

  // The `.counter` file lists every access to the cycle counter
  // (0x4000_2000), with its offset and COUNT in its access cycle, e.g.
  //
  //   read  000 COUNT=37
  always @(posedge clock) begin
    if (reset_n && recording && dut.psel_counter && dut.penable && dut.pready_counter) begin
      if (dut.pwrite) begin
        $fdisplay(counter_fd, "write %h COUNT=%0d", dut.paddr, count);
      end else begin
        $fdisplay(counter_fd, "read  %h COUNT=%0d", dut.paddr, count);
      end
    end
  end

  // ------------------------------------------------------------------
  // Output
  // ------------------------------------------------------------------

  // Is there a second instruction in execute (pc2)?
  function automatic bit pc2_valid();
    return pc2 !== 32'hFFFF_FFFF;
  endfunction

  // `pc=<pc>`, and ` pc2=<pc2>` if there's a second instruction in execute
  function automatic string pcs_now();
    if (pc2_valid()) begin
      return $sformatf("pc=%h pc2=%h", pc, pc2);
    end
    return $sformatf("pc=%h", pc);
  endfunction

  // Is the instruction at `addr` in execute this cycle, as pc or as pc2?
  function automatic logic in_execute(logic [31:0] addr);
    return (pc == addr) || (pc2_valid() && pc2 == addr);
  endfunction

  // pc2 valid while pc is empty is a core bug: say so in the cycle it
  // happens, and fail the run at the end (pc2_errors).
  int pc2_errors = 0;

  task automatic check_pc2(int cycle);
    if (pc2_valid() && pc === 32'hFFFF_FFFF) begin
      $display("ERROR: cycle %08d: pc2_o is %h, but pc_o is 32'hFFFF_FFFF (no instruction):", cycle, pc2);
      $display("ERROR:   pc2_o must be 32'hFFFF_FFFF whenever execute holds fewer than two instructions");
      pc2_errors++;
    end
  endtask

  // The trace: one line per cycle, with the PC of the instruction in
  // execute this cycle (and, when execute holds two, the younger one's,
  // as `pc2=`), then what's on the bus:
  //
  //   - an address phase, if there is one this cycle (htrans NONSEQ):
  //     `fetch` (hprot[0] clear), `read` or `write`, the address, and the
  //     size in bytes;
  //   - `wait`, if hready is low (the data phase on the bus goes on);
  //   - the data (`data=`), if a data phase ends this cycle: what was
  //     read, or written, as the whole 32-bit bus (all four byte lanes).
  //
  // In the first few cycles nothing has reached execute yet, so the PC
  // there is whatever the core puts out (probably x). For example:
  //
  //   cycle 00000006: pc=0000000c fetch 00000014 4 data=bf002001
  //   cycle 00000007: pc=0000000e write 20000004 4 data=200a2101
  //   cycle 00000008: pc=00000010 read 20000004 1 data=fffffffe
  //   cycle 00000009: pc=ffffffff read 40002000 4
  //   cycle 00000010: pc=ffffffff wait
  //
  // The cycle count is always 8 (decimal) digits, so the columns line up.
  // The cycle where the core asserts halt (the last one) ends with
  // `halt`:
  //
  //   cycle 00000042: pc=00000030 halt
  //
  // A cycle with two instructions in execute has both:
  //
  //   cycle 00000043: pc=00000032 pc2=00000034 read 20000008 4
  task automatic print_trace(int cycle);
    string line;

    line = $sformatf("cycle %08d: pc=%h", cycle, pc);
    if (pc2_valid()) begin
      line = $sformatf("%s pc2=%h", line, pc2);
    end

    if (dut.htrans[1] === 1 && dut.hprot[0] === 0) begin
      line = $sformatf("%s fetch %h %0d", line, dut.haddr, 1 << dut.hsize);
    end else if (dut.htrans[1] === 1 && dut.hwrite === 1) begin
      line = $sformatf("%s write %h %0d", line, dut.haddr, 1 << dut.hsize);
    end else if (dut.htrans[1] === 1) begin
      line = $sformatf("%s read %h %0d", line, dut.haddr, 1 << dut.hsize);
    end
    if (dut.hready !== 1) begin
      line = {line, " wait"};
    end else if (dp_active) begin
      line = $sformatf("%s data=%h", line, dp_write ? dut.hwdata : dut.hrdata);
    end

    if (halt === 1) begin
      line = {line, " halt"};
    end

    $display("%s", line);
    $fdisplay(trace_fd, "%s", line);
`ifdef DUMP_STATE
    $fdisplay(state_fd, "%s", line);
`endif
  endtask

  // Write every byte of SRAM that the program wrote or started with (see
  // sram_written), one per line, in $readmemh format: `@` and the offset
  // from the start of SRAM (so `@00000004` is 0x2000_0004), then the byte.
  task automatic dump_dmem();
    logic [31:0] word;
    for (int i = 0; i < SRAM_SIZE; i++) begin
      if (sram_written[i]) begin
        // Memory is stored as little-endian words: byte i is in word i/4.
        word = dut.memory.sram_array[i/4];
        $fdisplay(dmem_fd, "@%h %h", i, word[8 * (i % 4) +: 8]);
      end
    end
  endtask

  // The program file lists bytes, and memory stores words, so the
  // program is read here first, then packed into memory's Code region.
  logic [7:0] program_bytes [0:CODE_SIZE-1];

  task automatic load_program(string path);
`ifdef GATE_LEVEL_SIM
    // On the netlist, Code past the program reads 0, as on an FPGA (see
    // ahb_mem.sv); in the RTL simulation it stays X.
    foreach (program_bytes[i]) program_bytes[i] = 8'h00;
`endif
    $readmemh(path, program_bytes);
    for (int i = 0; i < CODE_SIZE / 4; i++) begin
      dut.memory.code_array[i] = {
        program_bytes[4*i + 3], program_bytes[4*i + 2],
        program_bytes[4*i + 1], program_bytes[4*i + 0]
      };
    end
  endtask

  // A .before.dmem lists bytes too, and only those bytes are loaded (the
  // rest keep what memory starts with: X, or in Verilator 0 or random). To
  // find which bytes it lists without relying on X, it's read twice, over
  // all-0s and over all-1s: a byte it lists is the same both times.
  logic [7:0] sram_bytes  [0:SRAM_SIZE-1];
  logic [7:0] sram_bytes1 [0:SRAM_SIZE-1];

  task automatic load_sram(string path);
    int fd;
    logic [31:0] word;
    fd = $fopen(path, "r");
    if (fd == 0) begin
      return;  // no file
    end
    $fclose(fd);
    $display("Loading %s into SRAM", path);
    foreach (sram_bytes[i]) sram_bytes[i] = 8'h00;
    foreach (sram_bytes1[i]) sram_bytes1[i] = 8'hff;
    $readmemh(path, sram_bytes);
    $readmemh(path, sram_bytes1);
    for (int i = 0; i < SRAM_SIZE; i++) begin
      if (sram_bytes[i] === sram_bytes1[i]) begin
        word = dut.memory.sram_array[i/4];
        word[8 * (i % 4) +: 8] = sram_bytes[i];
        dut.memory.sram_array[i/4] = word;
        sram_written[i] = 1;
      end
    end
  endtask

  // The file name at the end of a path, e.g. "fifteenNops" for
  // "test_programs/level0/01_fifteenNops/fifteenNops".
  function automatic string basename(string path);
    for (int i = path.len() - 1; i >= 0; i--) begin
      if (path[i] == "/") begin
        return path.substr(i + 1, path.len() - 1);
      end
    end
    return path;
  endfunction

  // ------------------------------------------------------------------
  // Run the program
  // ------------------------------------------------------------------

  // -------------------------------------------------------------------
  // The external interrupts (.irqs) and their latency
  // -------------------------------------------------------------------

  localparam int MaxEvents = 256;
  int          event_count = 0;
  int          event_irq      [MaxEvents];  // 0 or 2
  logic [31:0] event_pc       [MaxEvents];
  int          event_nth      [MaxEvents];
  int          event_delay    [MaxEvents];
  int          event_length   [MaxEvents];  // cycles, or 0 for `until`
  logic [31:0] event_until_pc [MaxEvents];
  int          event_seen     [MaxEvents];  // times pc has reached event_pc
  int          event_start    [MaxEvents];  // the first cycle the line is 1 (-1: not yet)
  bit          event_on       [MaxEvents];  // `until`: still 1

  task automatic read_irqs(string path);
    int    fd;
    int    n;
    string line;
    string word;
    string irq;
    string kw;
    int    value;
    int    pos;
    fd = $fopen(path, "r");
    if (fd == 0) begin
      return;  // no file: the lines stay 0
    end
    while (!$feof(fd)) begin
      line = "";
      n = $fgets(line, fd);
      // (Comments and blank lines are skipped.)
      if (line.len() >= 3 && line.substr(0, 1) != "//") begin
      if (event_count == MaxEvents) begin
        $fatal(1, "%s: more than %0d events", path, MaxEvents);
      end
      if ($sscanf(line, "%s at pc %h", irq, event_pc[event_count]) != 2 ||
          !(irq == "irq0" || irq == "irq2")) begin
        $fatal(1, "%s: expected `irq0 at pc <address> ...` or irq2, not: %s", path, line);
      end
      event_irq[event_count]      = (irq == "irq0") ? 0 : 2;
      event_nth[event_count]      = 1;
      event_delay[event_count]    = 0;
      event_length[event_count]   = 1;
      event_until_pc[event_count] = '0;
      event_seen[event_count]     = 0;
      event_start[event_count]    = -1;
      event_on[event_count]       = 0;
      // The optional words, after the address: look for each keyword.
      for (pos = 0; pos + 4 < line.len(); pos++) begin
        if (line.substr(pos, pos + 3) == "nth ") begin
          n = $sscanf(line.substr(pos + 4, line.len() - 1), "%d", event_nth[event_count]);
        end else if (pos + 6 < line.len() && line.substr(pos, pos + 5) == "delay ") begin
          n = $sscanf(line.substr(pos + 6, line.len() - 1), "%d", event_delay[event_count]);
        end else if (line.substr(pos, pos + 3) == "for ") begin
          n = $sscanf(line.substr(pos + 4, line.len() - 1), "%d", event_length[event_count]);
        end else if (pos + 9 < line.len() && line.substr(pos, pos + 8) == "until pc ") begin
          n = $sscanf(line.substr(pos + 9, line.len() - 1), "%h", event_until_pc[event_count]);
          event_length[event_count] = 0;
        end
      end
      event_count++;
      end
    end
    $fclose(fd);
    $display("Read %0d interrupt event(s) from %s", event_count, path);
  endtask

  // Each event, this cycle: has pc reached its address the nth time? Then
  // when does its line go up, and is it up next cycle? Called once a
  // cycle, after the trace line; sets irq0 and irq2 for the next cycle.
  logic [31:0] last_pc = 32'hFFFF_FFFF;
  logic [31:0] last_pc2 = 32'hFFFF_FFFF;
  bit          irq0_next = 0;
  bit          irq2_next = 0;

  task automatic drive_irqs(int now);
    bit next0;
    bit next2;
    bit up;
    next0 = 0;
    next2 = 0;
    for (int e = 0; e < event_count; e++) begin
      // (In execute now, and not in the cycle before: last_pc, last_pc2.)
      if (in_execute(event_pc[e]) &&
          !(last_pc == event_pc[e] || (last_pc2 !== 32'hFFFF_FFFF && last_pc2 == event_pc[e]))) begin
        event_seen[e]++;
        if (event_seen[e] == event_nth[e]) begin
          event_start[e] = now + 1 + event_delay[e];
          event_on[e]    = 1;
        end
      end
      if (event_length[e] == 0 && event_on[e] && event_start[e] >= 0 && event_start[e] <= now &&
          in_execute(event_until_pc[e])) begin
        event_on[e] = 0;  // `until`: down from the next cycle
      end
      up = 0;
      if (event_start[e] >= 0 && now + 1 >= event_start[e]) begin
        if (event_length[e] == 0) begin
          up = event_on[e];
        end else begin
          up = now + 1 < event_start[e] + event_length[e];
        end
      end
      if (up && event_irq[e] == 0) next0 = 1;
      if (up && event_irq[e] == 2) next2 = 1;
    end
    last_pc   = pc;
    last_pc2  = pc2;
    irq0_next = next0;
    irq2_next = next2;
  endtask

  // The lines change just after the clock edge, so each cycle's value is
  // there for the whole cycle.
  always @(posedge clock) begin
    #1;
    irq0 = irq0_next;
    irq2 = irq2_next;
  end

  // The latency, per line: the cycle it rose, until pc (or pc2) is its
  // handler.
  int          rose_at [3] = '{-1, -1, -1};
  bit          line_was [3] = '{0, 0, 0};
  logic [31:0] handler [3];

  task automatic measure_latency(int now);
    bit lines [3];
    lines[0] = (irq0 === 1);
    lines[1] = (dut.counter_irq === 1);
    lines[2] = (irq2 === 1);
    for (int k = 0; k < 3; k++) begin
      if (lines[k] && !line_was[k] && rose_at[k] < 0) begin
        rose_at[k] = now;
      end
      if (rose_at[k] >= 0 && in_execute(handler[k])) begin
        $display("IRQ_LATENCY irq%0d %0d", k, now - rose_at[k]);
        rose_at[k] = -1;
      end
      line_was[k] = lines[k];
    end
  endtask

  // Start the events over, for another run (RUNS).
  task automatic reset_irqs();
    for (int e = 0; e < event_count; e++) begin
      event_seen[e]  = 0;
      event_start[e] = -1;
      event_on[e]    = 0;
    end
    last_pc   = 32'hFFFF_FFFF;
    last_pc2  = 32'hFFFF_FFFF;
    irq0_next = 0;
    irq2_next = 0;
    for (int k = 0; k < 3; k++) begin
      rose_at[k]  = -1;
      line_was[k] = 0;
    end
  endtask

  string test;
  int    max_cycles;
  int    runs;
  int    run;
  int    cycle;
  int    run_start;
  bit    done;

  initial begin
    if (!$value$plusargs("TEST=%s", test)) begin
      $fatal(1, "usage: vvp program_tb +TEST=<dir>/<name> [+MAX_CYCLES=<n>] [+RUNS=<n>]");
    end
    if (!$value$plusargs("MAX_CYCLES=%d", max_cycles)) begin
      max_cycles = 10000000;
    end
    if (!$value$plusargs("RUNS=%d", runs)) begin
      runs = 1;
    end

    $display("Running %s", test);
    load_program({test, ".imem"});
    foreach (sram_written[i]) sram_written[i] = 0;
    load_sram({test, ".before.dmem"});
    read_irqs({test, ".irqs"});
    // Each external interrupt's handler: its vector (IRQ<N> is exception
    // 16 + N, at 4 * (16 + N)), without the Thumb bit.
    for (int k = 0; k < 3; k++) begin
      handler[k] = {program_bytes[4 * (16 + k) + 3], program_bytes[4 * (16 + k) + 2],
                    program_bytes[4 * (16 + k) + 1], program_bytes[4 * (16 + k)]} & ~32'd1;
    end

    trace_fd = $fopen({basename(test), ".trace"}, "w");
    dmem_fd  = $fopen({basename(test), ".after.dmem"}, "w");
    bus_fd   = $fopen({basename(test), ".bus"}, "w");
    leds_fd  = $fopen({basename(test), ".leds"}, "w");
    counter_fd = $fopen({basename(test), ".counter"}, "w");
`ifdef DUMP_STATE
    state_fd = $fopen({basename(test), ".state"}, "w");
`endif

    // Hold reset through one clock edge.
    reset_n = 0;
    @(posedge clock);
    #1;
    reset_n = 1;
    recording = 1;

    // Run until halt (and again, RUNS times in all).
    cycle     = 0;
    run       = 1;
    run_start = 0;
    done      = 0;
    while (!done) begin
      // The core and the bus change just after the rising edge, so the
      // middle of the cycle, after the falling edge, sees the whole cycle.
      @(negedge clock);
      #1;

      print_trace(cycle);
      check_pc2(cycle);
`ifdef DUMP_STATE
      state.print_state(state_fd);
`endif
      measure_latency(cycle);
      drive_irqs(cycle);
      // To see your core's registers and flags every cycle while debugging,
      // uncomment this and change the names (made up here) to match your
      // core.
      //
      // $display("  r0=%h r1=%h r2=%h r3=%h nzcv=%b",
      //          dut.cpu.my_regfile.regs[0], dut.cpu.my_regfile.regs[1],
      //          dut.cpu.my_regfile.regs[2], dut.cpu.my_regfile.regs[3],
      //          dut.cpu.my_regfile.nzcv);

      if (halt === 1 && run < runs) begin
        // End the halt cycle, then reset the core and peripherals through
        // one clock edge, and run the program again.
        $display("Halted at %s after %0d cycles; resetting", pcs_now(), cycle);
        @(posedge clock);
        #1;
        $display("reset");
        reset_irqs();
        $fdisplay(trace_fd, "reset");
        $fdisplay(bus_fd, "reset");
        $fdisplay(leds_fd, "reset");
        $fdisplay(counter_fd, "reset");
`ifdef DUMP_STATE
        $fdisplay(state_fd, "reset");
`endif
        reset_n = 0;
        @(posedge clock);
        #1;
        reset_n = 1;
        cycle++;
        run++;
        run_start = cycle;
      end else if (halt === 1) begin
        $display("Halted at %s after %0d cycles", pcs_now(), cycle);
        // End the halt cycle (a data phase ending in it takes effect).
        @(posedge clock);
        #1;
        done = 1;
      end else if (cycle - run_start == max_cycles) begin
        $display("No halt after %0d cycles; stopping", max_cycles);
        done = 1;
      end else begin
        @(posedge clock);
        #1;
        cycle++;
      end
    end
    recording = 0;

    dump_dmem();

    $fclose(trace_fd);
    $fclose(dmem_fd);
    $fclose(bus_fd);
    $fclose(leds_fd);
    $fclose(counter_fd);
    $display("Wrote %s.trace, .after.dmem, .bus, .leds and .counter", basename(test));
`ifdef DUMP_STATE
    $fclose(state_fd);
    $display("Wrote %s.state", basename(test));
`endif

    if (pc2_errors != 0) begin
      $fatal(1, "pc2_o was valid while pc_o was empty in %0d cycle(s) (see the ERROR lines)", pc2_errors);
    end
    $finish();
  end

endmodule : program_tb
