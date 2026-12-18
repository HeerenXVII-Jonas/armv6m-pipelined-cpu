# Week 11: Final Processor & Report
The starter repository for week 11. The web page has the feature menu, the report, the cycle rules and grading:
https://cseweb.ucsd.edu/classes/fa26/cse141-001/project-week11.html


## What changed from week 10
- **`pc2_o`**: `cpu_core` has a new output. When two instructions are in execute, `pc_o` is the older and `pc2_o` the younger. `pc2_o` is `32'hFFFF_FFFF` whenever execute holds fewer than two. This repository's [`rtl/cpu/cpu_core.sv`](rtl/cpu/cpu_core.sv) ties it to `32'hFFFF_FFFF`. A core from week 10 needs the port, `output logic [31:0] pc2_o,` after `pc_o`, and, unless it can have two instructions in execute, `assign pc2_o = 32'hFFFF_FFFF;`.
  - When `pc2_o` isn't `32'hFFFF_FFFF`, the trace shows it after the PC, e.g. `cycle 00000043: pc=00000032 pc2=00000034`, and both instructions count as reaching execute.
  - `pc2_o` must be `32'hFFFF_FFFF` whenever `pc_o` is. If it isn't, the run prints an `ERROR` line for that cycle and fails.
- **[`FEATURE_REPORT.md`](FEATURE_REPORT.md)** lists the menu's features. Mark the ones you want your core tested against; the file says how.
- **No `REPORT.md`**, so no `Memory profile:` line. `MEM_PROFILE` picks the memory profile, and without it the profile is `qspi` (see "Memory profiles" below).
- **Block RAM and the FPGA's multipliers**: `just test-programs-synth` and `just fmax` now handle them. Synthesis can use block RAM for a memory your RTL reads on the clock, and a multiplier for a `*`. A use the tools support simulates on the synthesized core and is timed by `just fmax`. Anything else stops both recipes with `error:` lines that name the memory or register in your RTL and say what to change.


## Files you must not change
These are the provided files. We test your core with our copies of them.

- `justfile`
- `scripts/` (every file in it)
- `rtl/top_level.sv`, `rtl/config_defines.vh`
- `rtl/ahb/` (`ahb_interconnect.sv`, `ahb_mem.sv`, `mem_profile.sv`, `ahb_to_apb.sv`, `pkg/ahb_pkg.sv`)
- `rtl/apb/led_apb.sv`
- `c/` (`startup.s`, `link.ld`, `lib.c`) and `startup/` (`vectors.s`, `asm.ld`)
- `testbench/program_tb.sv` (except the debugging example in it) and `testbench/counter_apb_tb.sv`
- `test_programs/suite/` (week 10's benchmarks) and `test_programs/submit/stress/passWord.results.dmem`

Everything else is yours: `rtl/cpu/`, `rtl/apb/cycle_counter.sv`, `FEATURE_REPORT.md`, and what you add.


## Tools
The same as week 10: OSS CAD Suite 2026-10-12 (`yosys -V` should print `Yosys 0.69+276`), the ARM GNU toolchain, and `just` 1.55.0 or newer.


## Commands
Run these from this directory. `just --list` shows them all.

- `just test-programs` runs every program in `test_programs/` and prints PASS or FAIL for each, with its instructions, cycles and CPI, and on `mram`, `sdram` and `qspi` week 10's budgets for each benchmark. Each program's full output is in `build/sim/<dir>/<program>.log`.
- `just test-program suite/01_memcopy` runs one program, prints a trace line per cycle, and ends with PASSED or FAILED. `+MAX_CYCLES=<n>` changes the cycle limit (default 10,000,000).
- `just test-programs-synth` synthesizes `cpu_core` and runs every program on the synthesized core. `just test-program-synth <program>` runs one.
- `just fmax [seeds]` (default 2) builds the system for the FPGA, places and routes it, and estimates the fastest clock. Its output is in `build/fmax/`.
- `just lint` runs Verilator's linter over the whole design.
- `just compile <program>` and `just assemble <program>` build a C or assembly program's `.imem`.

### Memory profiles
`MEM_PROFILE` picks the profile every program runs on: `mram`, `sdram`, `qspi`, or `none`, memory that never waits. Without it, `qspi`. For example, `MEM_PROFILE=none just test-programs`. There are no budgets for `none`. Each program's output starts with a `MEM_PROFILE <name>` line.

### Random wait states
`MEM_WAITS=<percent>` adds random wait states on top of the profile (e.g. `MEM_WAITS=30 just test-programs`), and `MEM_WAIT_SEED=<n>` picks another random sequence. For one program, add `+MEM_WAITS=<percent>` (and `+MEM_WAIT_SEED=<n>`) to `just test-program`.

### Verilator and Icarus
The program recipes simulate with Verilator. `SIM=icarus` uses Icarus instead. Verilator starts every register at a random value; `SEED=<n>` picks another set. `just test <name>` always uses Icarus.
