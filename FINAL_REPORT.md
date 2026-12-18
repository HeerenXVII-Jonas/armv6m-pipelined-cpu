# CSE 141 Final Processor Report — Group 2

> This file is a supporting memo on `VTOR`, `PendSV`, the write buffer, early branches and the branch target buffer, written for a more technical reader.

> **Reader Context (Preamble):**
> Please read this report as an **Internal SoC Architecture Review Memo** addressed to the **Director of Embedded Silicon & Principal Firmware Architect** at a microcontroller vendor. Our team (Group 2) is pitching our ARMv6-M processor core for continued engineering investment as the company's compact, **RTOS-ready industrial/IoT microcontroller IP**—targeting low-cost FPGAs (~20K LUT class, e.g., Gowin GW2AR-18) and pin-constrained external memory (`SDRAM` and `QSPI` Flash) where deterministic exception handling, relocatable firmware/bootloaders, and cache bit-efficiency matter far more than wide superscalar area bloat.

> **Scope of this memo:** This memo supports our final report, the team's slide deck (not included in this repository), with the engineering detail behind `VTOR`, `PendSV`, the write buffer, early branches and the branch target buffer. Sections 3 and 6 describe and measure the `VTOR` + `PendSV` feature on its own branch, on top of the Week 10 core and before the Week 11 features were merged. Section 4 describes and measures the write buffer on its branch, on top of early restart. Section 5 covers early branches and the branch target buffer. Early restart is covered in the deck (slides 20 and 29). `main` contains all six features (see `FEATURE_REPORT.md`). The performance results are on slides 28–30 and 39–40 of the slide deck and in [`WRITE_BUFFER_RESULTS.md`](WRITE_BUFFER_RESULTS.md). The combined core's results are on slides 32–33.

---

## 1. Executive Summary & Optimization Mandate

Across the term, we designed, verified, and synthesized a complete **5-stage pipelined ARMv6-M processor** (`IF → ID → EX → MEM → WB`) backed by an AHB-Lite bus manager, APB peripheral subsystem (`led_apb` and compare-interrupt `cycle_counter`), internal Private Peripheral Bus (PPB) `SysTick` timer and System Control Block (`SCB`), hardware exception stacking/unstacking sequencer, and a bit-budgeted split instruction/data cache hierarchy.

### What Our Core Optimizes For—and Why
Rather than chasing raw peak IPC on ideal zero-wait-state memory (`MEM_PROFILE=none`) at the expense of silicon area and clock frequency, our core optimizes for **memory-bound & OS-driven embedded execution efficiency (`Cycles / LUT-MHz`) under strict storage and area caps**:
1. **External Memory Resilience (`SDRAM` primary target, `MRAM`/`QSPI` compatible):** Real low-cost microcontrollers rarely have 1-cycle zero-wait SRAM for all code and data. Under the 4,500-bit cache storage cap, our asymmetric non-power-of-two split caches (**224 B 7-way D-Cache + 192 B 3-way I-Cache = 4,328 bits**) beat every `simple` and `good` cycle budget across all 6 benchmarks on `SDRAM` (**2.58× to 4.73× speedup** over uncached execution).
2. **Production OS & Bootloader Capability (`VTOR` + `PendSV` / ARM-compliant `ICSR`):** Bare-metal compute speed is useless if a commercial customer cannot run an RTOS (FreeRTOS, Zephyr) or field-update firmware via a bootloader. Adding **`VTOR` (`0xE000_ED08`)** and **`PendSV` (`#14`) with a full ARMv6-M `ICSR` (`0xE000_ED04`)** unlocks relocatable vector tables (Flash-to-SRAM vector relocation and bootloader handoff) and deferred preemptive context switching on `PSP`—at a measured hardware cost of **exactly +27 flip-flops (+0.46% FFs)**, **zero extra cycles** on every compute benchmark, and **zero degradation** to the data-cache critical timing path (**28.8 MHz** post-place-and-route `Fmax` on Tang Nano 20K, **66.9%** full-SoC LUT utilization, both measured on the `VTOR` + `PendSV` branch; the final core runs at 27.8 MHz, slide 32).

---

## 2. Full-Processor Microarchitecture Overview

```
                         ┌───────────────────────────────────────────────────┐
                         │               Internal PPB (MEM Bypass)           │
                         │  SysTick (0xE000_E010) │ SCB: ICSR/VTOR (0xED04/8)│
                         └───────────▲────────────┴─────────────▲────────────┘
                                     │ 1-cycle 0-stall R/W      │ vtor_tbloff[31:7],
                                     │                          │ pendsv/pendst/icsr
  ┌─────────┐   ┌─────────┐   ┌──────┴──────┐   ┌─────────┐   ┌─┴───────────────┐
  │   IF    │──▶│   ID    │──▶│     EX      │──▶│   MEM   │──▶│       WB        │
  │2-word   │   │Decoder  │   │ALU + 2c MUL │   │LSU +    │   │Single-port RF WB│
  │fetch buf│◀──│Early B/ │◀──│Branch +     │   │Multi    │   │+ Multi-load WB  │
  │+ boot   │   │BL redir │   │Special Regs │   │(LDM/STM)│   └─────────────────┘
  └────┬────┘   └─────────┘   └─────────────┘   └────┬────┘
       │                                             │
       ▼                                             ▼
  ┌──────────────┐                          ┌────────────────────┐
  │   I-Cache    │                          │ Exception Mem Port │◀── Exception Unit
  │ 192 B, 3-way │                          │  (Frame Push/Pop   │   (Vector @ VTOR +
  │  16 B line   │                          │   & Vector Fetch)  │    4*exc_num, MSP/PSP)
  └──────┬───────┘                          └─────────┬──────────┘
         │                                            │
         │                                  ┌─────────▼──────────┐
         │                                  │      D-Cache       │
         │                                  │   224 B, 7-way     │
         │                                  │ WB + Write-Around  │
         │                                  └───┬────────────┬───┘
         │                                      │   ┌────────▼────────┐
         │                                      │   │  Write Buffer   │
         │                                      │   │ 3 x 1 word,SRAM │
         │                                      │   └────────┬────────┘
         └────────────────────┬─────────────────┴────────────┘
                              ▼
                     ┌─────────────────┐
                     │   AHB Manager   │ (Data priority over IF; INCR4 line bursts)
                     └────────┬────────┘
                              ▼
                       AHB-Lite System Bus
```

### Key Term-Wide Datapath & Control Tradeoffs

| Subsystem | Design Choice | Alternative Considered | Quantitative / Engineering Justification |
| :--- | :--- | :--- | :--- |
| **Pipeline & Forwarding** | 5-stage (`IF/ID/EX/MEM/WB`) with full `EX→EX`, `MEM→EX`, and `SP` exception forwarding | 3-stage uncached / non-forwarded | Hides data hazards behind single-cycle ALU forwarding; an instruction that reads the register loaded by the instruction just before it waits 2 cycles (slide 7). |
| **Register-Offset Stores (`STR Rt, [Rn, Rm]`)** | 2-step ID decomposition (`step 1`: `Rn + Rm → st2_addr`; `step 2`: store `Rt`) | Adding a 3rd combinational read port to `register_file` | `STR` (reg) is rare in GCC `-Os` output; avoiding a 3rd 16×32 mux tree saves ~200 LUTs and leaves Read Port B available to `multi_transfer_unit` and `exception_unit` during stalls. |
| **Multiplier (`MULS`)** | 2-cycle registered product mapped to FPGA `MULT36X36` DSP slice | 1-cycle combinational `*` into ALU + flag mux | Prevents the 32×32 multiplier delay from chaining into NZCV flag generation and EX branch resolution, preserving core `Fmax` at negligible CPI cost. |
| **Unconditional Branches (`B`, `BL`)** | ID-stage early target adder & redirect (`id_branch_unit`) | Resolving all branches in EX (3 empty cycles) | Cuts the taken `B`/`BL` penalty in the base core to **2 empty cycles** using zero storage bits and without extending the EX flag critical path into ID. The final core adds early branches and a branch target buffer on top (slide 28). |
| **Block Transfers (`PUSH/POP/LDM/STM`)** | Dedicated `multi_transfer_unit` streaming back-to-back word beats with 16-entry reply FIFO | Microcoding as 16 separate decoded instructions | Sustains 1 word/cycle throughput on D-Cache hits while cleanly rolling back base-register writeback on precise mid-burst AHB faults. |
| **Cache Storage Allocation (4,500-bit cap)** | **224 B 7-way D-Cache** (`WRITE_BACK` + `WRITE_AROUND`) + **192 B 3-way I-Cache** (`16 B` lines, flip-flop arrays) | Symmetric `128 B + 256 B` power-of-two caches or `256 B + 256 B` (5,100 bits, over cap) | Non-power-of-two way counts (`7-way` / `3-way`) utilize **4,328 / 4,500 bits (96.2%)** (4,472 bits in the final core with the write buffer), cutting `06_tree` from 135,514 to **107,582 cycles (-20.6%)** and `05_interp` from 99,784 to **96,116 cycles** on `SDRAM`. Mapping arrays to FFs (`ram_style="logic"`) solved Tang Nano 20K's 648-cell `RAM16SDP4` limit. |

---

## 3. Deep Dive: `VTOR` and `PendSV` (`ICSR`) Architecture & Tradeoffs

*(The other Week 11 features merged into `main` are early branches and a branch target buffer, early restart, and the write buffer. The write buffer is covered in section 4, and early branches and the branch target buffer in section 5. Early restart is covered in the deck, slides 20 and 29.)*

### 3.1 Why Allocate Engineering Time to `VTOR` + `PendSV`?
From a product perspective, `VTOR` (`[vtor]`, 1 pt) and `PendSV` + ARM-compliant `ICSR` (`[pendsv]`, 1 pt) form the architectural boundary between a **toy bare-metal core** and an **OS-capable microcontroller**:
1. **Bootloader & Flash-to-SRAM Relocation (`VTOR` at `0xE000_ED08`):** Without `VTOR`, every exception vector fetch is hardcoded to `0x0000_0000`. A multi-stage bootloader cannot hand off interrupt ownership to an application image at a higher Flash offset, and latency-critical firmware on `QSPI` Flash cannot relocate its vector table into cached `SRAM` (`0x2000_xx80`) to avoid ~64-cycle QSPI Flash miss penalties on vector fetches.
2. **Deferred Preemptive RTOS Context Switching (`PendSV` #14 & `ICSR` at `0xE000_ED04`):** In ARMv6-M OS kernels (FreeRTOS, Zephyr), timer ticks (`SysTick`) and peripheral IRQs (`IRQ0–IRQ2`) must not directly swap thread stack pointers (`PSP`) if another ISR is active or pending. Instead, any ISR requests a context switch in **1 instruction** by writing `ICSR.PENDSVSET = 1` (`bit 28`). Software can also inspect or cancel pending system/external exceptions via `PENDSVCLR` (`bit 27`), `PENDSTSET`/`PENDSTCLR` (`bits 26:25`), `ISRPENDING` (`bit 22`), `VECTPENDING` (`bits 20:12`), and `VECTACTIVE` (`bits 8:0`).

### 3.2 Microarchitectural Design: MEM-Stage Internal PPB Bypass (`rtl/cpu/scb.sv`)
A critical design decision was **where** in the memory hierarchy to decode and service `ICSR` (`0xE000_ED04`) and `VTOR` (`0xE000_ED08`):

- **Rejected Alternative — AHB/APB Bus Subordinate or D-Cache Bypass Intercept:**
  Routing `0xE000_EDxx` through `u_lsu → u_exception_mem_port → u_dcache` bypass would (a) cost 3–5 cycles per `ICSR`/`VTOR` access, (b) require modifying the provided `ahb_interconnect.sv` (forbidden, as external `0xE000_xxxx` addresses map to the AHB default subordinate and return a 2-cycle `HRESP=ERROR`), and—most importantly—(c) **insert extra address-decode muxing directly onto `u_dcache.r_addr`**, which `nextpnr` static timing identifies as the **#1 critical path of the entire CPU (`34.68 ns`)**.
- **Chosen Design — Unified MEM-Stage PPB Bypass (`ppb_hit = systick_hit || scb_hit`):**
  We implemented a dedicated `scb` module ([rtl/cpu/scb.sv](rtl/cpu/scb.sv)) alongside `systick` in the `MEM` stage of [rtl/cpu/cpu_core.sv](rtl/cpu/cpu_core.sv):
  1. **Zero-Stall 1-Cycle Access:** When `data_access` in `MEM` targets `0xE000_ED04` or `0xE000_ED08` with a 32-bit word size (`lsu_req_size == 2'b10`), `scb_hit` suppresses `mem_memop` to `pipeline_control`, completing reads and writes in **1 cycle** without stalling `EX` or touching `u_lsu` / `u_dcache`.
  2. **Strict ARMv6-M Fault Compliance (§A3.2.1 & §B3.2.1):** Because `scb_hit` requires exact word-aligned addresses (`0xE000_ED04` or `0xE000_ED08`) and word size (`2'b10`), any unaligned access (e.g., `0xE000_ED05`, `0xE000_ED09`) or sub-word access (`STRB`/`LDRH`) leaves `scb_hit = 0` and falls through to `u_lsu` / AHB default subordinate, raising a **precise `HardFault`** without corrupting `ICSR` or `VTOR`. Likewise, `scb_sel` is gated by `!ex_mem_hold && !mem_squash`, so a younger `STR` to `ICSR`/`VTOR` behind an older faulting memory operation is cleanly squashed.
  3. **Hazard-Free `VTOR` / `ICSR` → Exception Ordering:** In [rtl/cpu/pipeline_control.sv](rtl/cpu/pipeline_control.sv), `safe_access()` treats all non-`0x00xx_xxxx`/`0x20xx_xxxx` addresses as non-preemptible (`irq_mem_ok = 0`), while synchronous `SVC`/`HardFault` wait for `drained` (`!data_access`). Consequently, a `STR` updating `VTOR` or `ICSR` in `MEM` is guaranteed to commit at the clock edge *before* an immediately following `SVC`, fault, or asynchronous interrupt fetches its vector from `{vtor_tbloff_i, 7'b0} + (exc_num << 2)` in [rtl/cpu/exception_unit.sv](rtl/cpu/exception_unit.sv).
  4. **Zero-Overhead Write-Back D-Cache Coherency for Relocated SRAM Vector Tables:** Because `exception_unit` issues vector reads through `u_exception_mem_port → u_dcache` (rather than `u_icache`), runtime `STR` updates to a relocated vector table in SRAM hit directly in the write-back data cache without requiring a cache flush.
  5. **Single-Source Arbitration & `VECTPENDING` Consistency:** In [rtl/cpu/exception_controller.sv](rtl/cpu/exception_controller.sv), `vect_pending_o` computes the highest-priority pending enabled exception (`PendSV #14 → SysTick #15 → IRQ0 #16 → IRQ1 #17 → IRQ2 #18` at equal priority 0), intentionally **ignoring `PRIMASK` and active handler state** per ARMv6-M §B3.2.4, while `ISRPENDING` (`bit 22`) reflects only external NVIC interrupts (`|irq_pending[3:1]`, excluding `PendSV` and `SysTick`) and `NMIPENDSET` (`bit 31`) is `RAZ/WI` (*"There is no NMI"*). The controller's dispatch mux directly reuses `vect_pending_o`, guaranteeing by construction that `ICSR.VECTPENDING` and hardware exception entry never diverge.

### 3.3 Real Hardware Bug Uncovered & Fixed During Verification
While building `custom/04_icsrExtIrqs`—an assembly stress test that pends all five asynchronous exceptions (`PendSV #14`, `SysTick #15`, `IRQ0 #16`, `IRQ1 #17`, `IRQ2 #18`) under `PRIMASK=1`, relocates `VTOR` to `0x0000_0200`, and unmasks them to verify back-to-back dispatch—the test initially failed with trace accumulator `r4 = 0x0004_0070` instead of `0x0004_5678` (`adds r4, #5/#6/#8` right before `bx lr` vanished on `SysTick`, `IRQ0`, and `IRQ2`, yet succeeded on `PendSV` and `IRQ1`!).

Cycle-by-cycle trace inspection revealed a **latent Week 10 D-Cache + `EXC_RETURN` write-port collision** in `cpu_core.sv`:
- Our `register_file` has a **single write port** shared across `exc_rf_we` (highest priority), `multi_rf_we`, and normal pipeline `reg_we_wb` (`WB` stage).
- In Week 8 (uncached memory), unstacking `r0` on `EXC_RETURN` (`BX LR`) always took $\ge 2$ cycles, so an older ALU instruction in `MEM` (`ex_mem.wb_ctl[2] == 1`) always retired through `WB` before `r0` returned from memory. Thus `drained_ret` only waited when `MEM` wrote `SP` (`r13`).
- With Week 10's `WRITE_BACK` + `WRITE_AROUND` D-Cache: `PendSV`'s initial frame push bypassed the cache (`WRITE_AROUND`), so `PendSV`'s `POP` missed (5 cycles—no collision) **and allocated the stack line into D-Cache**. Subsequent handlers (`SysTick`, `IRQ0`, `IRQ2`) hit on that cached stack frame in **1 cycle**, causing `exc_rf_we` (`r0` unstack) to fire on the exact cycle the handler's final ALU instruction (`adds r4, #imm`) reached `WB`, silently dropping `reg_we_wb`! (`IRQ1` happened to avoid the collision only because its APB store to `cycle_counter` kept the bus busy for 2 cycles.)
- **Fix:** Tightening `drained_ret` in [rtl/cpu/cpu_core.sv](rtl/cpu/cpu_core.sv) from `!(ex_mem.wb_ctl[2] && ex_mem.wb_ctl[6:3] == 4'd13)` to `!ex_mem.wb_ctl[2]` holds `BX LR` in `EX` for 1 cycle whenever *any* register-writing instruction occupies `MEM`, eliminating the write-port hazard across all memory profiles while actually *simplifying* the combinational cone (-4 comparator bits).

---

## 4. Deep Dive: Write Buffer

### 4.1 Why
The data cache is write-back on a hit but write-around on a miss, so a store that missed held the cache for a whole bus write, and the next load or store waited behind it. The write buffer (`[write-buffer]`, 1 pt) takes such a store, answers the core at once, and writes it to memory later ([rtl/cpu/write_buffer.sv](rtl/cpu/write_buffer.sv), connected in [rtl/cpu/dcache.sv](rtl/cpu/dcache.sv)).

We expected a small gain: the pipeline waits on a busy memory port in only 2.5 % of `SDRAM` cycles. We built it because it is small and self-contained.



### 4.2 Design Choices

| Design | Purpose |
| :--- | :--- |
| Buffer only stores to the 16 KiB of `SRAM` | Memory never returns an error there, so a store that has already been answered cannot lose a fault. Device and Code stores wait for the buffer to empty. |
| 3 entries of 48 bits (12-bit address, 32-bit data, 4 byte strobes), 144 bits | The short address let us fit three entries instead of the planned two. Storage is 4,472 of 4,500 bits. |
| A fill of a block with a buffered word waits for that word | Prevents a load from reading stale memory. A load hit can never alias a buffered word, because a store miss allocates nothing. |
| Address compare on the registered fill address, and no tag compare in the stall condition | Keeps the buffer off the slowest paths. |
| Merge only into the newest entry | One comparator, and stores are never reordered. |
| Loads go first | The buffer does not start a write while a load is being looked up, unless that load's fill is waiting for it. |
| Device accesses, halt and instruction fetches from `SRAM` wait for empty | Peripherals see stores in order, memory is complete at halt, and code copied to `SRAM` is written before it is fetched. |

### 4.3 Results
Six benchmarks, total cycles, against the early restart branch it was built on:

| Memory profile | Early restart | + Write buffer | Change |
| :--- | ---: | ---: | ---: |
| `none` | 456,035 | 449,253 | −1.5 % |
| `mram` | 671,681 | 620,838 | −7.6 % |
| `sdram` | 579,475 | 558,090 | −3.7 % |
| `qspi` | 1,618,406 | 1,563,180 | −3.4 % |

- **Where it helps:** programs that miss on stores. `02_memcopy_long` saves 27.5 % on `mram` and 12.1 % on `SDRAM`. `05_interp` barely changes. No benchmark is slower on any profile.
- **Against the estimate:** the `SDRAM` gain (3.5 percentage points of the base core's cycles) is above the 2.5 % we expected, because the buffer also frees the data cache during a store.
- **Area:** `just area` rises from 19,827 to 20,795 (+4.9 %).
- **Clock:** `just fmax`, seeds 1 and 2, gives 26.9 and 25.8 MHz without the buffer and 30.1 and 30.2 MHz with it. No buffer path is among the slowest listed. We read this as no timing cost, not as a speedup: two seeds is a small sample.

The per-benchmark numbers for all four profiles are in [`WRITE_BUFFER_RESULTS.md`](WRITE_BUFFER_RESULTS.md).

### 4.4 What Did Not Pay Off
- **Merging stores to the same word saved no cycles** on any benchmark. The buffer starts writing at once, so the previous entry is usually already on its way to the bus.
- **Depth hardly matters.** `06_tree` on `SDRAM` takes 95,049 cycles with 2 entries, 94,334 with 3 and 93,525 with 4, and 4 entries do not fit under the storage cap.

### 4.5 Verification and Open Issue
- The directed test [writeBuffer.s](test_programs/submit/features/02_writeBuffer/writeBuffer.s) and the benchmarks pass on all four profiles, in simulation and on the synthesized core. Simulation also passes with random wait states.
- We checked the test by breaking the design on purpose: it fails without the fill wait, the halt wait, the fetch wait or the lock on the entry being written. It cannot detect a missing wait before device accesses, which a single core cannot observe.
- **Open bug, older than the buffer:** if a program loads an `SRAM` word, writes new code over it and runs it, the old code can run, because the write-back cache holds the new word and instruction fetches bypass it. It is not yet fixed.

---

## 5. Deep Dive: Early Branches and the Branch Target Buffer

### 5.1 Why
In the base core, empty cycles after taken branches cost 14 % of `SDRAM` cycles, the largest loss in the core itself (slides 17 and 25). We attacked it in two steps.

### 5.2 Design Choices
- **Early branches (`[early-branches]`, 1 pt):** The base core already redirects `B` and `BL` in ID. Now ID also decides a `B<cond>` when its flags are already known, and a redirect requests its target in the same cycle. This needs no storage. If the instruction just before the `B<cond>` sets the flags, EX still decides it ([rtl/cpu/id_branch_unit.sv](rtl/cpu/id_branch_unit.sv)).
- **Branch target buffer (`[btb]`, 2 pts):** For each `B`, `BL` and `B<cond>` it holds, the buffer remembers the target and whether the branch was taken last time, so fetch can continue at the target right away. ID and EX check every prediction and undo a wrong one ([rtl/cpu/btb.sv](rtl/cpu/btb.sv)).

The buffer has 16 fully associative entries with not-recently-used replacement and takes 448 of the 512 bits allowed. It gave the lowest CPI of the four layouts we compared, on both CoreMark and the six benchmarks (slide 39). 

### 5.3 Results
We measured the six benchmarks and **CoreMark** ([custom/06_coremark](test_programs/custom/06_coremark)), a widely used embedded benchmark that runs 575,325 instructions here, almost three times as many as the six benchmarks together. Both use the base core plus branch prediction only, without early restart or the write buffer (slides 28, 39 and 40).

| CPI | Base core | Early branches | + BTB | Cycles saved |
| :--- | ---: | ---: | ---: | ---: |
| CoreMark, no wait states | 2.254 | 2.122 | **1.913** | 15.1 % |
| CoreMark, `SDRAM` | 2.810 | 2.680 | **2.426** | 13.7 % |
| Six benchmarks, no wait states | 2.421 | 2.287 | **2.110** | 12.9 % |
| Six benchmarks, `SDRAM` | 3.096 | 2.975 | **2.801** | 9.5 % |

With the buffer, the share of `B`, `BL` and `B<cond>` that cause no empty cycle rises from 29.5 % to 84.7 % on CoreMark and from 23.4 % to 90.8 % on the six benchmarks (no wait states, slide 39).

| Empty cycles after a taken branch (no wait states, code in the I-cache) | Base core | Early branches | + BTB, predicted correctly |
| :--- | ---: | ---: | ---: |
| `B`, `BL` | 2 | 1 | **0** |
| `B<cond>`, flags already known | 3 | 1 | **0** |
| `B<cond>` right after the instruction that sets its flags | 3 | 2 | **0** |

**Limit:** If the target is a 32-bit instruction such as `BL` that straddles two words, even a correct prediction costs one empty cycle. Returns (`BX LR`, `POP {pc}`) are not predicted; they account for 1.7 % of `SDRAM` cycles (slide 18).

---

## 6. Quantitative Evaluation: Performance, Area, and Timing (`Fmax`)

### 6.1 Benchmark Suite Performance (`MEM_PROFILE=sdram`)
Adding `VTOR`, `PendSV` (`ICSR`), and the `EXC_RETURN` writeback fix incurs **zero cycle penalty (0.00%)** across all six public benchmarks, meeting every `simple` and `good` budget on `SDRAM`:

| Benchmark | Instructions | Uncached Budget | `simple` Budget | `good` Budget | Week 10 Baseline Cycles | **`VTOR` + `PendSV` Branch Cycles (CPI)** | Speedup vs. Uncached |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `01_memcopy` | 13,727 | 142,421 | 49,777 | 49,777 | 30,130 | **30,130** (2.19) | **4.73×** |
| `02_memcopy_long` | 25,660 | 280,236 | 198,232 | 109,696 | 80,474 | **80,474** (3.14) | **3.48×** |
| `03_objsort` | 33,784 | 270,787 | 114,016 | 107,665 | 93,677 | **93,677** (2.77) | **2.89×** |
| `04_matmult` | 53,803 | 537,176 | 261,939 | 230,947 | 208,138 | **208,138** (3.87) | **2.58×** |
| `05_interp` | 41,253 | 452,663 | 168,274 | 128,051 | 96,116 | **96,116** (2.33) | **4.71×** |
| `06_tree` | 30,805 | 337,566 | 127,674 | 113,259 | 107,582 | **107,582** (3.49) | **3.14×** |

### 6.2 RTOS Context-Switch & Capability Verification Workloads
We wrote four self-checking architectural & system workloads in `test_programs/custom/` (`01_vtor` to `04_icsrExtIrqs`; the other programs in that folder come from the branch-prediction work) and verified them across `none`, `sdram`, and `qspi + 30% random wait states`, with warm-reset (`+RUNS=2`) and synthesized gate-level netlist (`test-program-synth`) runs:

| Custom Workload | What It Exercises & Proves | `SDRAM` Cycles (CPI) |
| :--- | :--- | ---: |
| `01_vtor` | `VTOR` reset (`0`, including warm reset `+RUNS=2`), walking-bit writability of all 25 `TBLOFF` bits `[31:7]`, `RES0` masking of `[6:0]`, dynamic runtime switching across 2 SRAM tables + 1 Code table for `SVC`, `PendSV`, `SysTick`, `IRQ1`, and `HardFault`, plus unaligned `VTOR` store fault isolation. | 3,477 (3.66) |
| `02_pendsv` | Full 32-bit `ICSR` compliance: `NMIPENDSET` RAZ/WI, `PENDSVSET`/`PENDSVCLR`, `PENDSTSET`/`PENDSTCLR`, `ISRPENDING` (external IRQs only), `VECTPENDING` ignoring `PRIMASK`, tie-breaking (`14 → 15 → 17`), `VECTACTIVE`, deferred `PendSV` inside `SVC_Handler`, self-re-pending inside `PendSV_Handler`, and sub-word/unaligned `ICSR` HardFaults. | 4,410 (4.96) |
| `03_rtosSwitch` | Preemptive 2-thread FreeRTOS-style kernel: relocates OS vectors to SRAM via `VTOR`, runs two concurrent threads on separate Process Stacks (`PSP`, `CONTROL.SPSEL=1`), triggers periodic `SysTick → ICSR.PENDSVSET`, saves/restores full `r4–r11` contexts in `PendSV_Handler`, and returns via `EXC_RETURN = 0xFFFF_FFFD`. | 8,825 (2.26)* |
| `04_icsrExtIrqs` | Simultaneous external `IRQ0` + `IRQ2` (`.irqs` stimulus), `IRQ1` (`cycle_counter`), `SysTick`, and `PendSV` with relocated Code `VTOR` (`0x0000_0200`), verifying `ISRPENDING`, `VECTPENDING` (`16` then `14`), and exact 5-handler drain order (`14 → 15 → 16 → 17 → 18`) across warm resets. | 571 (7.23) |

*\*Note: `8,825` cycles is for the 64-iteration RTOS configuration on `SDRAM`; the committed 256-iteration configuration (`SYST_RVR=1999`) scales cleanly to slow `QSPI + 30% random waits` without timer-thrashing.*

#### Cycle-Exact RTOS Context-Switch Breakdown (`03_rtosSwitch` Trace Analysis)
Inspecting `build/sim/rtosSwitch.pcs` exposes where cycles actually go during an OS tick preemption:
- **Hardware exception entry via SRAM-relocated `VTOR` (warm in cache):** **12 cycles** (1 vector read through D-Cache + 8-word frame push + pipeline fill).
- **`STR` to `ICSR.PENDSVSET` inside `SysTick_Handler`:** **1 cycle** (internal MEM-stage PPB bypass; 0 bus cycles).
- **`SysTick_Handler` `BX LR` → `PendSV_Handler` first instruction in `EX`:**
  - **Warm in D-Cache:** **24 cycles** (12 cycles unstacking `SysTick`'s 8-word frame + 12 cycles immediately re-stacking the *exact same* 8-word frame for `PendSV`).
  - **Cold / evicted on `QSPI + 30% random waits`:** up to **293 cycles** when stack line fills stall on external serial Flash!

### 6.3 Synthesis Area & Post-Place-and-Route `Fmax` (Tang Nano 20K / GW2AR-18)

*These are the measurements of the `VTOR` + `PendSV` branch alone. The final core on `main`, with all Week 11 features, runs at 27.8 MHz (best of two seeds, against 27.9 MHz for the base core) and needs 12.2 % more area than the base core (slide 32). Its six benchmarks take 491,845 cycles on `SDRAM`, and all 24 test programs pass on every memory profile, in simulation and on the synthesized core (slide 41).*

| Metric (`yosys 0.69+276` + `nextpnr-himbaechel`) | Week 10 Baseline (`cpu_core`) | **`VTOR` + `PendSV` branch `cpu_core`** | Delta |
| :--- | ---: | ---: | ---: |
| **Flip-Flops (`DFF*`)** | 5,867 (`1,038 DFFRE`) | **5,894 (`1,065 DFFRE`)** | **+27 FFs (+0.46%)** |
| **LUTs (`LUT1–LUT4`)** | 14,206 | **13,565** | -641 LUTs (-4.51%)* |
| **ALU Carry Cells** | 628 | **631** | +3 ALUs |
| **`just area` Total Score** | 20,701 | **20,090** | **-611 (-2.95%)** |
| **Special Resources (Free)** | `1 MULT36X36`, `25 RAM16SDP4` | **`1 MULT36X36`, `25 RAM16SDP4`** | 0 change |
| **Full-SoC LUT Utilization (`fmax_top`)** | ~72% (Week 10) | **13,868 / 20,736 LUTs (66.9%)** | Fits comfortably |
| **Estimated `Fmax` (Best of 2 P&R Seeds)** | 29.9 MHz *(Yosys 0.66, so not the same tool version as the other columns)* | **28.8 MHz (`34.68 ns`, Seed 1; `28.0 MHz` Seed 2)** | Critical path unchanged |

*\*ABC9 LUT packing improved slightly after unifying `vect_pending_o` arbitration and simplifying `drained_ret`'s register-number comparator.*

**Critical Path Analysis (`just fmax`):**
Every single one of the top 8 slowest paths in `nextpnr` starts at the data cache's held address register (`u_dcache.r_addr → msp` at `34.68 ns`, `→ u_dcache.r_wdata` at `32.84 ns`, `→ psp` at `32.73 ns`, `→ id_ex` at `32.66 ns`). **Zero paths** through `u_scb`, `vtor_tbloff`, or `pendsv_pending_q` appear in the critical timing report—confirming that our MEM-stage PPB bypass completely isolated `VTOR` and `ICSR` from the `u_dcache` timing bottleneck.

---

## 7. Engineering Roadmap: What Should (and Should *Not*) Be Built Next

If management allocates another engineering sprint to this IP, our quantitative measurements dictate a clear priority order—and an equally clear list of traps to avoid:

1. **DO NEXT FOR RTOS CUSTOMERS — `NVIC` (`SHPR2`/`SHPR3`) + `Tail-Chaining` (Highest ROI for RTOS Workloads):**
   - *Order:* For the product as a whole, the deck funds two speed fixes first, same-cycle cache hits and single-register `LDM`s as normal loads. These two features follow once a customer needs interrupt priorities (slide 36).
   - *Why:* Right now, without `NVIC` (`SHPR3`), all configurable exceptions share priority `0` (tie-broken by exception number `14 < 15 < 16..18`). A real RTOS configures `PendSV` to the *lowest* priority (`0xC0`) so nested high-priority `IRQ0–2` handlers complete before `PendSV` swaps threads. Furthermore, our `03_rtosSwitch` trace proved that transitioning from `SysTick_Handler` exit to `PendSV_Handler` entry wastes **24 cycles warm (and up to 293 cycles on cold QSPI)** unstacking and immediately re-stacking the identical 8-word frame. Implementing `tail-chaining` ($\le 8$ cycles by skipping pop+push and fetching `VTOR + 4*vect_pending_o` directly on `EXC_RETURN`) eliminates **67%+ of back-to-back ISR handoff latency** for <100 LUTs.
2. **DONE — `Early Restart` / `Write Buffer` in the Memory Subsystem (now in `main`):**
   - *Why it was chosen:* On `SDRAM` and `QSPI`, CPI was `2.19–3.87`—dominated by 4-word `INCR4` cache refill latency and `WRITE_AROUND` store stalls, not by 1-CPI core front-end throughput.
   - *Result:* Early restart cut the six benchmarks on `SDRAM` from 616,117 to 579,475 cycles (−5.9 %). The write buffer cut them further to 558,090 cycles (−3.7 % relative, 3.5 percentage points of the base) for +4.9 % area (`WRITE_BUFFER_RESULTS.md`, slides 29–30). Early branches and the branch target buffer, also in `main`, cut `SDRAM` CPI from 3.096 to 2.801 (−9.5 %, slide 28).
3. **DO NOT DO — Wide `Full Dual-Issue` on This Target Tier:**
   - *Why not:* Our core already consumes **66.9% of the Tang Nano 20K's LUTs** (74 % with branch prediction, slide 40) (primarily flip-flop cache muxing), and our single-write-port `register_file` + `u_dcache.r_addr → msp/id_ex` critical path (`34.68 ns`) leaves little slack. Doubling read/write ports on `register_file` (4R/2W) and duplicating decode/forwarding muxes for dual-issue would push LUT utilization near/over 90% (degrading `nextpnr` routing congestion and `Fmax` by 15–25%) while yielding negligible wall-clock gain on `SDRAM`/`QSPI` workloads where instructions already wait on memory (`CPI 2.2–3.9`). Investing those gates in the two speed fixes on slide 36 and, for RTOS customers, `NVIC + Tail-Chaining` delivers a far stronger commercial microcontroller.

---

## 8. Known Limitation

If software rewrites code in SRAM while that line is in the data cache, the core can run the old instruction, even after `DSB` and `ISB`. Instruction fetches from SRAM go straight to memory, and the new instruction can still be waiting in the write-back data cache. The bug is in the base core and in the final core (slide 35).
