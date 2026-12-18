#!/usr/bin/env python3
"""Estimate the fastest clock your core can run at on the Tang Nano 20K (see `just fmax`).

    fmax.py <build dir> <seeds> <source files...>       seeds 1 to <seeds> (`just fmax`)
    fmax.py <build dir> --seed <n> <source files...>    seed <n> only (`just fmax-seed`)

Synthesizes scripts/fmax_top.sv (the whole top_level: your cpu_core and cycle_counter on the
AHB-Lite bus, with ahb_mem in block RAM) with yosys, places and routes it with nextpnr once per
seed (each seed is a different placement), and estimates the shortest clock period from the
delays nextpnr reports. Prints each placement's estimate, the best one, and its slowest paths,
one for each register (or memory) they end at.

nextpnr's own "Max frequency" is wrong for this design, for four reasons this script fixes:

- nextpnr has no delays for some small LUTs (LUT1, LUT2, LUT3) and for the pass-through LUT it
  puts in front of some flip-flops, so it leaves out every path through one. They are given the
  delay of the matching LUT4 input.
- nextpnr has no delays at all for the DSP cells (the multipliers a `*` becomes, a good use of
  the FPGA's hard blocks), so it leaves out every path
  through one. They are given the delays from Gowin's own timing analysis (the 32x32 one's
  raised to match what a board measured). A path inside a DSP cell with registers inside is
  given the whole cell's delay (see DSP_DELAY).
- nextpnr has no delays for some of the block RAM's pins (what a memory array read on the
  clock can become), so it leaves out every path through one. They are given the delays of the
  block RAM's other pins, or Gowin's own.
- nextpnr treats a falling-edge clock as an unrelated clock, and times no path between it and
  the rising edge. This week nothing may use the falling edge (ahb_mem takes in the address phase
  at the rising edge, like every register), so every path gets the whole period. Earlier weeks'
  memory worked on the falling edge, and the script's timing still handles that (MEM_PHASE) for
  the course staff's own builds.

Every flip-flop and memory in your design must be clocked by `posedge clock`, the board's clock
straight from the clock input: no falling edge, and no clock made by logic (to hold a register,
give it an enable). This script stops on any other, and says what clocks it, since it can't time
those paths. It also never prints an estimate that leaves out a path. Every path through every
part of the FPGA your design uses must be timed, by nextpnr or by a delay this script adds. If a
part isn't (a kind of cell scripts/gowin_cells.py doesn't list as timed, or a configuration of
one it doesn't list; or a pin with no delay), the script stops and names the part. It also
stops on every setup the gate-level build (`just test-programs-synth`) refuses, with the same
message.

The result is a static estimate: the clock period at which every path in your design meets
nextpnr's delay model. A real board often runs faster, but should not be slower. Each seed places
the design differently, which changes its timing, so it tries several. Now and then nextpnr
can't route a placement: that seed is skipped, and the next one tried in its place (until
MAX_FAILED have failed). `just fmax-seed` runs only the seed it's given, so it stops instead.
"""
import json
import os
import re
import subprocess
import sys
import time
from collections import Counter, defaultdict

sys.dont_write_bytecode = True  # no __pycache__ in scripts/ from the import below
import gowin_cells  # scripts/gowin_cells.py: which cells, set up which ways, this script can time
import gowin_lib  # scripts/gowin_lib.py: stubs of the FPGA's cells

sys.setrecursionlimit(1000000)

# The Tang Nano 20K's FPGA, and pins for the clock (its 27 MHz crystal), reset (the USB serial
# port's receive pin), and the output (an LED).
DEVICE = 'GW2AR-LV18QN88C8/I7'
FAMILY = 'GW2A-18C'
PINS = {'clock': 4, 'reset_in': 70, 'watch': 15}

# nextpnr's LUT4 delays (min, typical, max; ns) for the C8/I7 speed grade, input I0..I3.
LUT_ARCS = {0: (0.344, 0.446, 0.549), 1: (0.363, 0.466, 0.569),
            2: (0.289, 0.375, 0.462), 3: (0.231, 0.300, 0.370)}
# The DSP multipliers (what a `*` becomes), unregistered, which nextpnr has no delays for at all:
# from Gowin's own timing analysis (Gowin EDA 1.9.11.03, GW2AR-LV18QN88C8/I7, 2026-10-21), the
# largest delay from any operand bit (A, B) to any output bit, and from the sign and select
# inputs. Gowin's LUT4 there is 0.57 ns, nextpnr's largest LUT4 input 0.569: the same corner.
# MULT36X36 is the exception: Gowin gives 3.78 ns, but on the board it takes about that long while
# adders take 0.64 of their delay here, so it gets 6.0 ns, the same margin (board check 2026-10-22).
DSP_ARCS = {'MULT9X9': (3.64, 0.43), 'MULT18X18': (3.64, 0.43), 'MULT36X36': (6.0, 0.43)}
# The DSP cells with registers inside, and the other DSP cells
# (MULTALU..., MULTADDALU18X18, ALU54D, PADD...). Gowin's timing only gives delays at the cell's
# edge, and some of its numbers leave out the multiply. So this script times every path inside
# the cell as one slow step: from any input that has no register, or from any register inside
# the cell, to any register inside the cell or to DOUT, it takes the cell's whole delay with no
# registers (DSP_DELAY). A real path inside the cell is only part of that, so this can only make
# the estimate slower, never faster. See fix_dsp().
# - DSP_DELAY: the largest delay from any input to DOUT, from Gowin's own timing analysis (Gowin
#   EDA 1.9.11.03, GW2AR-LV18QN88C8/I7, one build of each cell with no registers, in each mode,
#   2026-12-03). MULT36X36 uses 6.0 ns, as in DSP_ARCS. MULTALU36X18 also gets 6.0, a bound:
#   Gowin gives 3.78 ns, but the cell has a multiplier 36 bits wide inside, and this script
#   charges a 36-bit multiply (MULT36X36) 6.0. The adders on their own (ALU54D, the
#   54-bit adder; PADD9 and PADD18, the pre-adders) get 3.78 ns, Gowin's number for a multiply
#   followed by the 54-bit adder (MULTALU18X18, MULTADDALU18X18). Gowin's own numbers for the
#   adders alone (0.33 ns for 54 bits, 0.47 ns for 18) are too small to trust.
# - DSP_SETUP: the largest setup Gowin gives for any DSP input with a register (CE: 0.421 ns).
#   Gowin gives no setup for the registers further inside, so they get this one too.
# - DSP_CLOCK_TO_OUT: the largest clock-to-out, from Gowin's timing (0.248 ns from PADD's
#   register, 0.223 from a multiplier's output register) and Gowin's datasheet (DS102, Table
#   3-15: at most 0.25 ns from the input register, 0.08 from the pipeline register, 0.04 from
#   the output register).
DSP_DELAY = {'MULT9X9': 3.64, 'MULT18X18': 3.64, 'MULT36X36': 6.0, 'MULTALU18X18': 3.78,
             'MULTALU36X18': 6.0, 'MULTADDALU18X18': 3.78, 'ALU54D': 3.78, 'PADD9': 3.78,
             'PADD18': 3.78}
DSP_SETUP = 0.421
DSP_CLOCK_TO_OUT = 0.25
# For each DSP cell, its inputs this script can time (by nextpnr's pin names, without the bit
# number), and the register parameters that put a register on that input. An input counts as
# registered only if all of them are 1. Any other input (the cascade inputs CASI, SIA, SIB, ...)
# has no timing, so the script stops if a signal drives it.
# MULTADDALU18X18 has two of most inputs (A0 and A1, ...; nextpnr numbers A1's bits after A0's).
SIGNS = {'ASIGN': ['ASIGN_REG'], 'BSIGN': ['BSIGN_REG']}
DSP_INPUTS = {
    'MULT9X9': {'A': ['AREG'], 'B': ['BREG'], **SIGNS, 'ASEL': [], 'BSEL': []},
    'MULT18X18': {'A': ['AREG'], 'B': ['BREG'], **SIGNS, 'ASEL': [], 'BSEL': []},
    'MULT36X36': {'A': ['AREG'], 'B': ['BREG'], **SIGNS, 'ZERO_SIGN': []},
    'MULTALU18X18': {'A': ['AREG'], 'B': ['BREG'], 'C': ['CREG'], 'D': ['DREG'], **SIGNS,
                     'DSIGN': ['DSIGN_REG'], 'ACCLOAD': ['ACCLOAD_REG0']},
    'MULTALU36X18': {'A': ['AREG'], 'B': ['BREG'], 'C': ['CREG'], **SIGNS,
                     'ACCLOAD': ['ACCLOAD_REG0']},
    'MULTADDALU18X18': {'A': ['A0REG', 'A1REG'], 'B': ['B0REG', 'B1REG'], 'C': ['CREG'],
                        'ASIGN': ['ASIGN0_REG', 'ASIGN1_REG'], 'BSIGN': ['BSIGN0_REG', 'BSIGN1_REG'],
                        'ACCLOAD': ['ACCLOAD_REG0'], 'ASEL': [], 'BSEL': []},
    'ALU54D': {'A': ['AREG'], 'B': ['BREG'], **SIGNS, 'ACCLOAD': ['ACCLOAD_REG']},
    'PADD9': {'A': ['AREG'], 'B': ['BREG'], 'ASEL': [], 'ADDSUB': []},
    'PADD18': {'A': ['AREG'], 'B': ['BREG'], 'ASEL': [], 'ADDSUB': []},
}
CLOCK_PINS = ('CLK', 'CLKA', 'CLKB')
# The block RAM (SP, SPX9, SDPB, SDPX9B, DPB, DPX9B), for the pins nextpnr has no delays for.
# From Gowin's own timing analysis (Gowin EDA 1.9.11.03, GW2AR-LV18QN88C8/I7, one build of
# each cell in each read mode, 2026-12-02), or nextpnr's number where it is larger.
# - Clock to data out: Gowin 2.26 ns (nextpnr 2.259) when reading straight out. With the
#   output register on (READ_MODE 1), Gowin gives 0.307 ns. But then the read itself happens
#   inside the block RAM a cycle earlier, and neither tool times that, so 2.26 counts for both:
#   a path out of the block RAM is never faster than the read.
# - Setup, by pin (without its port letter or bit number): 0.035 ns for the address, data,
#   block select and write enable (nextpnr 0.034); 0.087 for the clock enable (nextpnr 0.086).
#   The output register's clock enable (OCE) has none in Gowin's timing; nextpnr gives 0.086
#   or 0.096, so 0.096. The reset: Gowin 0.035, nextpnr 0.437, so 0.437.
BLOCK_RAM_CLOCK_TO_OUT = 2.26
BLOCK_RAM_SETUP = {'AD': 0.035, 'DI': 0.035, 'BLKSEL': 0.035, 'WRE': 0.035, 'CE': 0.087,
                   'OCE': 0.096, 'RESET': 0.437}

# Where a falling-edge register's clock edge falls, as a fraction of the period after the rising
# edge (none this week: see the docstring).
MEM_PHASE = 8 / 16
# How many words Code holds: ahb_mem's default CODE_SIZE (1 KiB), which fmax_top uses.
CODE_WORDS = 1024 // 4
# How many seeds may fail to place or route (each replaced by the next seed) before giving up.
MAX_FAILED = 3


def run(cmd, log, cwd, may_fail=False):
    """Runs cmd in cwd, its output in log. Stops if it fails, or returns False if may_fail."""
    with open(os.path.join(cwd, log), 'w') as f:
        result = subprocess.run(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT)
    if result.returncode and not may_fail:
        stop(f'{cmd[0]} failed: see {os.path.join(cwd, log)}')
    return result.returncode == 0


def triple(text):
    return tuple(float(v) / 1000 for v in text.split(':'))


def read_sdf(path):
    """-> edges[node] = [(node, (min, typ, max))], setup[node] = ns, celltype[instance],
    falling = instances whose setup checks are against the clock's falling edge."""
    edges = defaultdict(list)
    setup = {}
    celltype = {}
    falling = set()
    instance = kind = None
    for line in open(path):
        line = line.strip()
        m = re.match(r'\(INTERCONNECT (\S+) (\S+) \(([^)]*)\)', line)
        if m:
            edges[m.group(1)].append((m.group(2), triple(m.group(3))))
            continue
        m = re.match(r'\(CELLTYPE "([^"]*)"\)', line)
        if m:
            kind = m.group(1)
            continue
        m = re.match(r'\(INSTANCE (\S*)\)', line)
        if m:
            instance = m.group(1)
            celltype[instance] = kind
            continue
        m = re.match(r'\(IOPATH (\S+) (\S+) \(([^)]*)\)', line)
        if m:
            edges[f'{instance}/{m.group(1)}'].append((f'{instance}/{m.group(2)}', triple(m.group(3))))
            continue
        m = re.match(r'\(SETUPHOLD \(\w+ (\S+)\) \((\w+) (\S+)\) \(([^)]*)\)', line)
        if m:
            node = f'{instance}/{m.group(1)}'
            setup[node] = max(setup.get(node, 0), triple(m.group(4))[2])
            if m.group(2) == 'negedge':
                falling.add(instance)
    return edges, setup, celltype, falling


def fix_delays(edges, setup, celltype, dsp_settings):
    """Add the delays nextpnr lacks: LUTs, the DSP cells, the block RAM's pins it has none for
    (see BLOCK_RAM_SETUP), and the LUT RAM's (RAM16SDP4) write data and clock enable, given its
    write address's setup. `dsp_settings` ({cell: {parameter: value}}) says how each DSP cell is
    set up."""
    fixed = defaultdict(list)
    pins = defaultdict(set)
    wired = defaultdict(set)  # {cell: its pins that a wire goes to or from}
    for src, outs in edges.items():
        fixed[src] = list(outs)
        for node in [src] + [dst for dst, _ in outs]:
            instance, _, pin = node.rpartition('/')
            if (celltype.get(instance) in DSP_ARCS
                    and not dsp_registers(dsp_values(instance, dsp_settings))):
                pins[instance].add(pin)
        for dst, _ in outs:
            if src.rpartition('/')[0] != dst.rpartition('/')[0]:
                for node in (src, dst):
                    wired[node.rpartition('/')[0]].add(node.rpartition('/')[2])
    for instance, used in pins.items():
        operand, control = DSP_ARCS[celltype[instance]]
        for pin in used:
            delay = (operand if re.match(r'[AB](\\\[|\d|$)', pin) else
                     control if re.match(r'(ASIGN|BSIGN|ASEL|BSEL)$', pin) else None)
            if delay is not None:
                fixed[f'{instance}/{pin}'] += [(f'{instance}/{out}', (delay,) * 3)
                                               for out in used if out.startswith('DOUT')]
    for instance, kind in celltype.items():
        if kind in ('LUT1', 'LUT2', 'LUT3'):
            for pin in range(int(kind[3])):
                fixed[f'{instance}/I{pin}'].append((f'{instance}/F', LUT_ARCS[pin]))
        elif kind == 'LUT4' and f'{instance}/I3' not in edges and 'passthrough' in instance:
            fixed[f'{instance}/I3'].append((f'{instance}/F', LUT_ARCS[3]))
        elif kind == 'RAM16SDP4':
            write = max(ns for node, ns in setup.items() if node.startswith(f'{instance}/WAD'))
            for pin in [f'DI\\[{bit}\\]' for bit in range(4)] + ['CE']:
                setup.setdefault(f'{instance}/{pin}', write)
        elif kind in ('SP', 'SDP', 'DP'):
            fix_block_ram(instance, kind, wired[instance], fixed, setup)
        elif kind in DSP_INPUTS:
            values = dsp_values(instance, dsp_settings)
            if kind not in DSP_ARCS or dsp_registers(values):
                fix_dsp(instance, kind, values, wired[instance], fixed, setup)
    return fixed


def dsp_values(instance, dsp_settings):
    """-> {parameter: value} for a DSP cell, by its name in nextpnr's timing data."""
    name = instance.replace('\\', '')
    if name not in dsp_settings:
        stop(f'fmax.py: no settings for the DSP cell {name} (a bug in this script)')
    return dsp_settings[name]


def dsp_registers(values):
    """-> the register parameters that are 1 on a DSP cell (AREG, PIPE_REG, OUT_REG, ...)."""
    return [name for name, value in values.items() if re.search(r'REG\d?$', name) and value == 1]


def fix_dsp(instance, kind, values, wired, fixed, setup):
    """Give a DSP cell with registers inside (or one of the other DSP cells) its delays,
    as DSP_DELAY's comment says. Inside the cell, one made-up node `~inside` stands for where all
    its inputs meet (its multiply and adder), and one made-up register `~register` for every
    register past the inputs (the pipeline register, the output register, the accumulator):
    - an input with a register: a setup (DSP_SETUP). So do CE and RESET.
    - an input without one: a wire into ~inside, which takes no time (the delay comes after).
    - every register (its clock pin): DSP_CLOCK_TO_OUT into ~inside.
    - ~inside to ~register (if the cell has any register past its inputs): DSP_DELAY, then the
      setup.
    - DOUT: with the output register, DSP_CLOCK_TO_OUT from the clock. So too for a multiplier
      (MULT...) with only the pipeline register: every input goes through the multiply before
      that register, and after it there's no logic (Gowin: 0.223 ns from the clock). Otherwise,
      DSP_DELAY from ~inside.
    Any other pin (a cascade input or output) gets nothing, so if a signal uses it, the script
    stops."""
    inside, register = f'{instance}/~inside', f'{instance}/~register'
    clock = f'{instance}/CLK'
    registers = dsp_registers(values)
    out_register = (values.get('OUT_REG', 0) == 1
                    or (kind in DSP_ARCS and values.get('PIPE_REG', 0) == 1))
    for pin in wired:
        node = f'{instance}/{pin}'
        stem = re.sub(r'(\\\[\d+\\\]|\d+)$', '', pin)
        params = DSP_INPUTS[kind].get(stem)
        if stem == 'DOUT':
            if out_register:
                fixed[clock].append((node, (DSP_CLOCK_TO_OUT,) * 3))
            else:
                fixed[inside].append((node, (DSP_DELAY[kind],) * 3))
        elif stem in ('CE', 'RESET') or (params and all(values.get(p, 0) == 1 for p in params)):
            setup[node] = DSP_SETUP
        elif params is not None:
            fixed[node].append((inside, (0.0,) * 3))
    if registers:
        fixed[clock].append((inside, (DSP_CLOCK_TO_OUT,) * 3))
    if set(registers) - {p for params in DSP_INPUTS[kind].values() for p in params}:
        fixed[inside].append((register, (DSP_DELAY[kind],) * 3))
        setup[register] = DSP_SETUP


def fix_block_ram(instance, kind, wired, fixed, setup):
    """Give a block RAM (nextpnr's SP, SDP or DP) the delays nextpnr lacks for the pins that are
    wired: a clock-to-out for every data output (DO, DOA, DOB), and a setup for every input.
    nextpnr leaves some out: port B of the dual port (DP), the second port's pins that it wires
    up on the single port (SP: ADB, CEB, ...), OCE, and the data bits it moves to other pins
    (a 32-bit SP or SDPB uses DO32-34 and DI32-34). An input gets nextpnr's setup for the same
    kind of pin on the same cell if it has one (CEB gets CE's), else BLOCK_RAM_SETUP's."""
    def kind_of_pin(pin):
        """-> the pin without its bit number and port letter: ADB3 -> AD, CEB -> CE."""
        stem = re.sub(r'(\\\[\d+\\\]|\d+)$', '', pin)
        return stem[:-1] if stem[-1:] in ('A', 'B') and stem[:-1] in BLOCK_RAM_SETUP else stem
    nextpnr_setup = defaultdict(list)
    for node, ns in setup.items():
        if node.startswith(f'{instance}/'):
            nextpnr_setup[kind_of_pin(node.rpartition('/')[2])].append(ns)
    port_clock = {'DO': 'CLK' if kind == 'SP' else 'CLKB', 'DOA': 'CLKA', 'DOB': 'CLKB'}
    for pin in wired:
        node = f'{instance}/{pin}'
        stem = re.sub(r'(\\\[\d+\\\]|\d+)$', '', pin)
        if stem in port_clock:
            clock = f'{instance}/{port_clock[stem]}'
            if not any(dst == node for dst, _ in fixed[clock]):
                fixed[clock].append((node, (BLOCK_RAM_CLOCK_TO_OUT,) * 3))
        elif pin not in CLOCK_PINS and node not in setup:
            same = kind_of_pin(pin)
            if nextpnr_setup[same]:
                setup[node] = max(nextpnr_setup[same])
            elif same in BLOCK_RAM_SETUP:
                setup[node] = BLOCK_RAM_SETUP[same]


def untimed(edges, setup, celltype, netlist):
    """-> {(cell type, cell): {pin}} for every cell pin that a signal passes through but that has
    no timing (from nextpnr, or added by fix_delays), so every path through it would be missing
    from the estimate. A signal here is anything but a constant (a pin tied to 0 or 1 carries
    none). Such a pin is:
    - an input that a signal reaches by a wire, with no delay onward and no setup check;
    - an output that drives a wire, with no delay into it, on a cell that some signal reaches
      (a clock included). Without the delay, no path starts or goes on from there.
    A cell nextpnr leaves out of the SDF altogether is named from the synthesized netlist
    (`netlist`: {cell: type}). The I/O buffers (the harness's pins) don't count. Also every clock
    pin not driven by the clock input (or by the one inverter of it that clocks the memory) is
    reported as pin "clock": this script assumes every clock edge comes from the board's clock,
    and nextpnr places a latch as a flip-flop clocked by its enable, leaving out the latch's open
    (D to Q) path. A LUT RAM (RAM16SDP4) comes with four LUT4s (`<RAM>_LUT0` to 3) that share its
    read address and drive nothing; the RAM cell itself times the read, so they're skipped."""
    cell_of = lambda node: node.rpartition('/')[0]
    wires = [(src, dst) for src, outs in edges.items() for dst, _ in outs if cell_of(src) != cell_of(dst)]
    driver = {dst: src for src, dst in wires}
    kind_of = lambda node: (celltype.get(cell_of(node))
                            or netlist.get(cell_of(node).replace('\\', ''), 'unknown'))
    # A cell is named by its type in the netlist (nextpnr renames some: SDPX9B is its SDP).
    kind_in_netlist = lambda cell: netlist.get(cell.replace('\\', ''), celltype.get(cell, 'unknown'))
    constant = lambda node: kind_of(node) in ('GOWIN_GND', 'GOWIN_VCC', 'GND', 'VCC')
    is_clock_input = lambda node: kind_of(node) in ('IBUF', 'BUFG')

    def good_clock(src):
        """Is `src` the clock input, its inverter, or a constant (an unused clock pin)?"""
        if kind_of(src) == 'LUT1':
            return is_clock_input(driver.get(cell_of(src) + '/I0', ''))
        return is_clock_input(src) or constant(src)
    # The pins each cell's own delays go from (inputs) and to (outputs), and the cells a signal
    # reaches: by a wire, or by a delay from a clock pin (a register's clock isn't in the SDF).
    delay_from = {src for src, outs in edges.items() for dst, _ in outs if cell_of(src) == cell_of(dst)}
    delay_to = {dst for src, outs in edges.items() for dst, _ in outs if cell_of(src) == cell_of(dst)}
    reached = ({cell_of(dst) for src, dst in wires if not constant(src)}
               | {cell_of(node) for node in delay_from if node.rpartition('/')[2] in CLOCK_PINS})
    result = defaultdict(set)
    for src, dst in wires:
        cell, _, pin = dst.rpartition('/')
        if pin in CLOCK_PINS:
            if not good_clock(src):
                result[(kind_in_netlist(cell), cell)].add('clock')
            continue
        if constant(src):
            continue
        if (kind_of(dst) == 'LUT4' and celltype.get(re.sub(r'_LUT\d$', '', cell)) == 'RAM16SDP4'
                and not edges.get(f'{cell}/F')):
            continue
        if kind_of(dst) not in ('OBUF', 'IOBUF', 'TBUF') and dst not in delay_from and dst not in setup:
            result[(kind_in_netlist(cell), cell)].add(pin)
        if kind_of(src) not in ('IBUF', 'IOBUF') and cell_of(src) in reached and src not in delay_to:
            result[(kind_in_netlist(cell_of(src)), cell_of(src))].add(src.rpartition('/')[2])
    return result


def clocking(edges, celltype, falling):
    """-> {clock pin: (edge, lateness in ns)} for every clock pin in use: 'rise' or 'fall', and
    how much later than an ordinary flip-flop its clock arrives. yosys makes the falling-edge
    clock with a LUT (an inverter), so that clock is late by the LUT and its wires."""
    driver = {}
    for src, outs in edges.items():
        for dst, delay in outs:
            if dst.rpartition('/')[2] in CLOCK_PINS or celltype.get(dst.rpartition('/')[0], '').startswith('LUT'):
                driver[dst] = (src, delay[2])
    wires = Counter(round(d, 3) for dst, (_, d) in driver.items() if dst.rpartition('/')[2] in CLOCK_PINS)
    ordinary = wires.most_common(1)[0][0] if wires else 0.0
    result = {}
    for dst, (src, wire) in driver.items():
        instance, _, pin = dst.rpartition('/')
        if pin not in CLOCK_PINS:
            continue
        lut = src.rpartition('/')[0]
        if celltype.get(lut, '').startswith('LUT'):
            into = driver.get(f'{lut}/I0', (None, ordinary))[1]
            late = (into - ordinary) + LUT_ARCS[0][2] + wire
            result[dst] = ('rise' if instance in falling else 'fall', late)
        elif celltype.get(lut) == 'rPLL' and src.endswith('/CLKOUTP'):
            result[dst] = ('rise' if instance in falling else 'fall', wire - ordinary)
        else:
            result[dst] = ('fall' if instance in falling else 'rise', wire - ordinary)
    return result


def clock_pin(node, clocks):
    """-> the clock pin that times a cell's pin. A block RAM with two clocks (CLKA, CLKB) times
    each port's pins by its own: ADB, DOB, CEB and the like by CLKB, and on the simple dual port
    (whose port A only writes and port B only reads) DI by CLKA and DO, OCE by CLKB."""
    instance, _, pin = node.rpartition('/')
    if f'{instance}/CLKA' in clocks and f'{instance}/CLKB' in clocks:
        stem = pin.rstrip('0123456789')
        port = 'B' if stem.endswith('B') or stem in ('DO', 'OCE') else 'A'
        return f'{instance}/CLK{port}'
    return next((f'{instance}/{clk}' for clk in CLOCK_PINS if f'{instance}/{clk}' in clocks), None)


def arrivals(edges, starts):
    """-> best(node): the latest a signal from any start node (node -> ns at the start) reaches
    `node`, and which start it came from: (ns, start node), or None if none reaches it."""
    into = defaultdict(list)
    for src, outs in edges.items():
        for dst, delay in outs:
            into[dst].append((src, delay[2]))
    memo = {}

    def best(node):
        if node in memo:
            return memo[node]
        memo[node] = None
        result = (starts[node], node) if node in starts else None
        for src, delay in into.get(node, ()):
            r = best(src)
            if r is not None and (result is None or r[0] + delay > result[0]):
                result = (r[0] + delay, r[1])
        memo[node] = result
        return result

    return best


def name(node):
    """A readable name for a register or memory: without yosys's suffixes and bit numbers."""
    text = node.rpartition('/')[0].replace('\\', '')
    text = re.sub(r'_(DFF|DPX|SDP|SP|DP|LUT|MUX|ALU)\w*$', '', text)
    return re.sub(r'(\[\d+\]|\.\d+)+$', '', text)


def netlist_cells(path):
    """-> {cell: type} for the synthesized netlist (yosys's JSON)."""
    return {name: cell['type'] for module in json.load(open(path))['modules'].values()
            for name, cell in module['cells'].items()}


def dsp_cells(path):
    """-> {cell: {parameter: value}} for every DSP cell in the synthesized netlist (yosys's JSON,
    flattened into fmax_top)."""
    top = json.load(open(path))['modules']['fmax_top']
    tied = gowin_cells.constants(top)
    return {name: gowin_cells.settings(cell, tied) for name, cell in top['cells'].items()
            if cell['type'] in DSP_INPUTS}


def untimed_settings(path):
    """-> [(type, cell, why)] for every cell in the synthesized netlist (yosys's JSON) that this
    script has no timing for: a kind of cell scripts/gowin_cells.py doesn't list as timed, or one
    set up in a way it doesn't list."""
    return gowin_cells.problems(json.load(open(path))['modules']['fmax_top'], 'timed')


def misclocked(path):
    """-> {what's wrong: {register: how many bits}} for every flip-flop, latch and memory in the
    synthesized netlist (yosys's JSON, flattened into fmax_top) that isn't clocked by the rising
    edge of fmax_top's `clock` (after its input buffer). This script times every path as
    starting and ending at that one edge, so any other clock (a falling edge, or a clock made by
    logic, such as a gated one) would leave paths out of the estimate, or time them wrongly.
    A register is named by its cells' names, less what synthesis adds (`count_DFFR_Q_3` is a bit
    of `count`)."""
    top = json.load(open(path))['modules']['fmax_top']
    clock = {top['ports']['clock']['bits'][0]}
    for cell in top['cells'].values():
        if cell['type'] in ('IBUF', 'BUFG') and cell['connections']['I'][0] in clock:
            clock.add(cell['connections']['O'][0])
    # A clock pin tied off is unused (as an unregistered DSP multiplier's CLK is).
    tied = gowin_cells.constants(top)
    result = defaultdict(Counter)
    for name, cell in top['cells'].items():
        kind, ports = cell['type'], cell['connections']
        register = re.sub(r'(_(DFF|DL)[A-Z]*_Q(_\d+)?|(\.\d+)+)$', '', name)
        if kind.startswith('DL'):
            result['latches (always_latch, or an always_comb that leaves a value unset)'][register] += 1
            continue
        for pin in CLOCK_PINS:
            bit = ports.get(pin, ['0'])[0]
            if bit in ('0', '1', 'x', 'z') or bit in tied:
                continue
            if bit not in clock:
                result['clocked by logic, not by clock'][register] += 1
            elif kind.startswith('DFFN'):
                result['clocked by the falling edge of clock'][register] += 1
    return result


def stop(text):
    """Stops with `text`, every line of it starting with "error:", as the gate-level build's
    refusals do (gowin_cells.report)."""
    sys.exit('\n'.join('error: ' + line for line in text.rstrip('\n').splitlines()))


# Where your cpu_core is in fmax_top (its `system`, top_level, has it as `cpu`): left off the
# names in messages, so that they are the names inside your core, as in the gate-level build's.
CORE = 'system.cpu.'


def refuse(problems):
    """Stops, naming every part of the design this script can't time (`problems`: [(cell type,
    cell, what's wrong)]), with the message the gate-level build prints (gowin_cells.report)."""
    sys.exit(gowin_cells.report(problems, 'error: ', CORE))


def predict(sdf, netlist, within=None, dsp_settings=None):
    """-> {register: (period it needs in ns, the register its slowest path starts at)}, for
    every register and memory. `within` (instance name prefixes) keeps only the paths inside
    those instances, for a build where the core is part of a larger design; the clocks are still
    found from the whole design. `dsp_settings` is dsp_cells()'s answer for the netlist."""
    edges, setup, celltype, falling = read_sdf(sdf)
    clocks = clocking(edges, celltype, falling)
    if within:
        edges = {src: [(dst, d) for dst, d in outs if dst.startswith(within)]
                 for src, outs in edges.items() if src.startswith(within)}
        setup = {node: ns for node, ns in setup.items() if node.startswith(within)}
    edges = fix_delays(edges, setup, celltype, dsp_settings or {})
    missing = untimed(edges, setup, celltype, netlist)
    if missing:
        # Pins named without their bit numbers: DO, not DO0, DO1, ...
        pins = {part: sorted({re.sub(r'(\\\[\d+\\\]|\d+)$', '', pin) for pin in names} - {'clock'})
                for part, names in missing.items()}
        refuse([(kind, cell, 'has pins that `just fmax` has no delay for ('
                 + ', '.join(pins[(kind, cell)]) + '). That is a gap in the course\'s tools')
                for kind, cell in missing if pins[(kind, cell)]]
               + [(kind, cell, 'is clocked by something other than the clock input')
                  for (kind, cell), names in missing.items() if 'clock' in names])
    edge_of = lambda node: clocks.get(clock_pin(node, clocks), ('rise', 0.0))
    starts = [n for n in edges if n.rpartition('/')[2] in CLOCK_PINS]
    # Every clock arrives at the same time: on the board the memory has its own clock (not
    # yosys's inverter), so the inverter's delay doesn't count.
    best = {launch: arrivals(edges, {n: 0.0 for n in starts if edge_of(n)[0] == launch})
            for launch in ('rise', 'fall')}
    needs = {}
    for end, setup_ns in setup.items():
        capture = edge_of(end)[0]
        for launch in ('rise', 'fall'):
            r = best[launch](end)
            if r is None:
                continue
            # A path into the memory has MEM_PHASE of the period, one out of it the rest, any
            # other the whole period.
            delay = r[0] + setup_ns
            if (launch, capture) == ('rise', 'fall'):
                period = delay / MEM_PHASE
            elif (launch, capture) == ('fall', 'rise'):
                period = delay / (1 - MEM_PHASE)
            else:
                period = delay
            if period > needs.get(name(end), (0,))[0]:
                needs[name(end)] = (period, name(r[1]))
    return needs


def main():
    build = sys.argv[1]
    if sys.argv[2] == '--seed':
        seeds, sources = [int(sys.argv[3])], sys.argv[4:]
    else:
        seeds, sources = list(range(1, int(sys.argv[2]) + 1)), sys.argv[3:]
    os.makedirs(build, exist_ok=True)
    # Code's contents: made-up words, every one different.
    with open(os.path.join(build, 'code.hex'), 'w') as f:
        for i in range(CODE_WORDS):
            f.write(f'{i * 2654435761 & 0xffffffff:08x}\n')
    with open(os.path.join(build, 'fmax_top.cst'), 'w') as f:
        for port, pin in PINS.items():
            f.write(f'IO_LOC "{port}" {pin};\n')

    print('Synthesizing...', flush=True)
    start = time.monotonic()
    # The sources go in a slang command file, which (unlike yosys's command line) takes quoted
    # paths, so a path with a space in it works. First a library of the FPGA's cells, as stubs
    # (see gowin_lib.py).
    stubs = os.path.join(build, 'gowin-stubs')
    gowin_lib.write_library(None, stubs)
    with open(os.path.join(build, 'sources.f'), 'w') as f:
        f.write(f'-y "{os.path.abspath(stubs)}"\n')
        for s in sources:
            f.write(f'"{os.path.abspath(s)}"\n')
    run(['yosys', '-q', '-l', 'yosys.log', '-p', '''
        plugin -i slang
        read_slang --single-unit -D TARGET_FPGA -D SYNTHESIS --top fmax_top -G CODE_INIT_FILE="code.hex" -f sources.f
        synth_gowin -family gw2a -top fmax_top
        tee -o stat.txt stat
        write_json fmax_top.json
    '''], 'yosys.out', build)
    print(f'  took {time.monotonic() - start:.0f} s', flush=True)

    wrong = misclocked(os.path.join(build, 'fmax_top.json'))
    if wrong:
        stop('Every flip-flop and memory in your design must be clocked by `posedge clock`\n'
                 "(the board's clock, straight from the clock input). These aren't:\n"
                 + ''.join(f'  {sum(regs.values())} bits {what}, in '
                           + ', '.join(sorted(regs)[:4]) + (', ...' if len(regs) > 4 else '') + '\n'
                           for what, regs in sorted(wrong.items()))
                 + 'To make a register hold its value (a stall, say), keep `posedge clock` and give\n'
                 'it an enable: `always_ff @(posedge clock) if (enable) q <= d;`\n')
    problems = untimed_settings(os.path.join(build, 'fmax_top.json'))
    if problems:
        refuse(problems)
    # Setups that time fine but that the open-source tools build wrong for a board (if
    # gowin_cells.py lets them through at all): printed with the result, at the end.
    warning = gowin_cells.warning_report(
        json.load(open(os.path.join(build, 'fmax_top.json')))['modules']['fmax_top'], CORE)
    netlist = netlist_cells(os.path.join(build, 'fmax_top.json'))
    dsp_settings = dsp_cells(os.path.join(build, 'fmax_top.json'))
    results = []
    failed = []
    single = len(seeds) == 1
    total = len(seeds)
    while seeds:
        seed = seeds.pop(0)
        print(f'Placing and routing, seed {seed}' + ('' if single else f' ({len(results) + 1} of {total})')
              + '...', flush=True)
        start = time.monotonic()
        log = f'nextpnr_seed{seed}.log'
        if not run(['nextpnr-himbaechel', '--json', 'fmax_top.json', '--device', DEVICE,
                    '--vopt', f'family={FAMILY}', '--vopt', 'cst=fmax_top.cst', '--seed', str(seed),
                    '--timing-allow-fail', '--sdf', f'seed{seed}.sdf'], log, build,
                   may_fail=not single):
            failed.append(seed)
            print(f'  seed {seed}: nextpnr failed (see {os.path.join(build, log)})', flush=True)
            if len(failed) == MAX_FAILED:
                stop(f'nextpnr failed on {MAX_FAILED} seeds ({", ".join(map(str, failed))}):'
                         f' see their logs in {build}')
            seeds.append(max(seeds + [seed]) + 1)
            print(f'  trying seed {seeds[-1]} in its place', flush=True)
            continue
        needs = predict(os.path.join(build, f'seed{seed}.sdf'), netlist, dsp_settings=dsp_settings)
        if not needs:
            stop('No paths between registers: is your cpu_core connected to its ports?')
        period = max(p for p, _ in needs.values())
        results.append((period, seed, needs))
        print(f'  seed {seed}: {period:6.2f} ns ({1000 / period:5.1f} MHz), took '
              f'{time.monotonic() - start:.0f} s', flush=True)

    period, seed, needs = min(results)
    print()
    print((f'Best of {len(results)}' if len(results) > 1 else 'Estimate')
          + f': {period:.2f} ns ({1000 / period:.1f} MHz), seed {seed}')
    print()
    print('The slowest paths there, by the register (or memory) they end at, and the clock')
    print('period each one needs:')
    for end, (ns, start) in sorted(needs.items(), key=lambda kv: -kv[1][0])[:8]:
        print(f'  {ns:6.2f} ns  {start} -> {end}')
    print()
    print('This is a static estimate; real boards may outperform it, but should not be worse.')
    if warning:
        print()
        print(warning)
        print()
    if failed:
        print('Skipped seed' + ('s ' if len(failed) > 1 else ' ') + ', '.join(map(str, failed))
              + ': nextpnr failed.')
    print('Builds, logs, and timing data are in', build)


if __name__ == '__main__':
    main()
