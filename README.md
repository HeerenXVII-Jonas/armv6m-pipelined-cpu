# ARMv6-M Five-Stage Pipelined CPU

A Cortex-M0-class CPU core written in SystemVerilog, with caches, an AHB-Lite bus, APB peripherals and an ARMv6-M exception model. It runs compiled C programs, including CoreMark, and is synthesized for a Gowin FPGA (Tang Nano 20K class).

**Interactive block diagram:** https://heerenxvii-jonas.github.io/armv6m-pipelined-cpu/

Hover or click any block or wire in the diagram to see what it does, which signals it carries, and how it fits into the pipeline.

## Features

**Pipeline**
- ARMv6-M Thumb ISA (16-bit instructions plus 32-bit `BL`, `MRS`, `MSR`, `ISB`)
- Five stages (IF, ID, EX, MEM, WB) with full forwarding, load-use stall detection and branch flushing
- Early branch resolution in ID and a 16-entry branch target buffer
- 2-cycle multiplier mapped to the FPGA's DSP block
- `PUSH`/`POP`/`LDM`/`STM` handled by a dedicated multi-transfer unit

**Memory system**
- 192 B 3-way instruction cache and 224 B 7-way write-back data cache
- Early restart and a 3-entry write buffer
- AHB-Lite bus manager with APB peripherals (LED register, compare-interrupt cycle counter)

**Exceptions and system features**
- SVC, HardFault, SysTick and external IRQs with hardware stacking and unstacking
- Banked MSP/PSP stack pointers, `PRIMASK`/`CPS`, precise faults
- `VTOR` (relocatable vector table) and `PendSV` with an ARMv6-M `ICSR`, enough to run a small preemptive RTOS context switch (`test_programs/custom/03_rtosSwitch`)

## Repository layout

| Path | Contents |
|---|---|
| `index.html` | Interactive block diagram (served by GitHub Pages) |
| `rtl/cpu/` | The CPU core: pipeline stages, caches, exception logic, SCB, SysTick |
| `rtl/ahb/`, `rtl/apb/`, `rtl/top_level.sv` | Bus fabric, memory models and peripherals |
| `testbench/` | Simulation testbenches |
| `test_programs/` | Benchmarks and self-checking test programs (C and assembly) |
| `c/`, `startup/` | C runtime, linker scripts and vector table |
| `scripts/`, `justfile` | Simulation, synthesis, area and Fmax flows |
| `FINAL_REPORT.md` | Design report with measurements |
| `BUILDING.md` | How to build, simulate and synthesize |

## Building and running

The flow uses Verilator, Yosys and nextpnr (OSS CAD Suite), the ARM GNU toolchain and `just`. See [BUILDING.md](BUILDING.md) for details. For example:

```bash
just test-programs                       # run every test program
just test-program custom/03_rtosSwitch   # run one program with a per-cycle trace
just fmax                                # place and route, report Fmax
```

## About

Built as a team project for UCSD CSE 141 (Computer Architecture), Fall 2026. The bus, memory models, build scripts and some test programs were provided by the course staff; the CPU core in `rtl/cpu/` and the custom tests are the team's own work.
