# ARMv6-M Five-Stage Pipelined CPU

Interactive block diagram of a Cortex-M0-class CPU core written in SystemVerilog.

**Live diagram:** https://heerenxvii-jonas.github.io/armv6m-pipelined-cpu/

Hover or click any block or wire in the diagram to see what it does, which signals it carries, and how it fits into the pipeline.

## The core

- **ISA:** ARMv6-M Thumb (16-bit instructions plus the 32-bit `BL`, `MRS`, `MSR`, `ISB`)
- **Pipeline:** five stages (IF, ID, EX, MEM, WB) with full forwarding, load-use stall detection and branch flushing
- **Exception model:** SVC, HardFault, SysTick and external IRQs, with hardware stacking and unstacking, banked MSP/PSP stack pointers, `PRIMASK`/`CPS`, and precise faults
- **Memory system:** AHB-Lite interconnect with APB peripherals
- **Verification:** Verilator lint-clean, with a 59-test gate-level regression suite

## About

This repository contains only the block diagram. It was built as a team project for UCSD CSE 141 (Computer Architecture); the RTL source is not published here.

The diagram is a single self-contained HTML file (`index.html`) with no external dependencies. It supports light and dark mode.
