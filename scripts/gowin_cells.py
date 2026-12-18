#!/usr/bin/env python3
"""Which of the FPGA's cells the gate-level simulation can model, and which fmax.py can time.

    gowin_cells.py <netlist.json>

A synthesized netlist is made of cells: the FPGA's LUTs and flip-flops, and its hard blocks,
such as block RAM (what a memory read on the clock can become) and the DSP multipliers (what a
`*` becomes). A cell can be set up in several ways (its configuration): by its parameters, such
as a block RAM's port widths, and by pins tied to a constant. For each kind of cell, CELLS lists
the configurations that

- the gate-level simulation (`just test-programs-synth`) has a checked model for, and
- scripts/fmax.py (`just fmax`) can time.

For block RAM and DSP cells the two lists are the same, and every setup listed was also
checked on a real board.

Run on a netlist (yosys's JSON, from `just synthesize`), this script stops with a message if
the netlist has a cell the gate-level simulation has no model for, or one set up in a way a
board gets wrong. The message names the register or memory in your core that the cell came
from, says what's wrong in terms of your RTL, and says what to change. `just test-programs-synth`
runs it before building the simulator. fmax.py uses the same table, through problems(), and
prints the same message, through report().
"""
import json
import re
import sys
import textwrap
from collections import defaultdict

# Every configuration, or none.
EVERY = [{}]
NONE = []

# The FPGA's logic cells: yosys's simulation models cover them, and fmax.py times them.
LOGIC = ['LUT1', 'LUT2', 'LUT3', 'LUT4', 'MUX2_LUT5', 'MUX2_LUT6', 'MUX2_LUT7', 'MUX2_LUT8', 'ALU',
         'DFF', 'DFFE', 'DFFS', 'DFFSE', 'DFFR', 'DFFRE', 'DFFP', 'DFFPE', 'DFFC', 'DFFCE',
         'IBUF', 'OBUF', 'GND', 'VCC', 'RAM16SDP4']
# Logic cells that yosys's models cover but fmax.py doesn't time: flip-flops clocked by the
# falling edge (DFFN...), latches (DL...), a plain 2-to-1 mux, and a tristate buffer. fmax.py
# stops on the first two because of their clock, before it gets to this table.
UNTIMED_LOGIC = ['DFFN', 'DFFNE', 'DFFNS', 'DFFNSE', 'DFFNR', 'DFFNRE', 'DFFNP', 'DFFNPE',
                 'DFFNC', 'DFFNCE', 'DL', 'DLE', 'DLC', 'DLCE', 'DLP', 'DLPE', 'DLN', 'DLNE',
                 'DLNC', 'DLNCE', 'DLNP', 'DLNPE', 'MUX2', 'TBUF']

# A configuration is a dict: a parameter's name -> the values it may have, and 'tied' -> {pin:
# the constant it must be tied to, most significant bit first}. A parameter or pin it doesn't
# name may be anything. A parameter the netlist leaves out has the value in the cell's
# 'defaults'.
#
# The DSP cells. Both flows take the same DSP setups: those a board run found clean
# (scripts/gowin_dsp_sim.v models them), with
# - a synchronous reset only: fmax.py has no delay for an asynchronous one (see DSP_DELAY there);
# - the cascade input (CASI) and the shift-chain inputs (SIA, SIB, SI, SBI) tied to 0, and the
#   shift selects (ASEL, BSEL) not taking them: a chain from another DSP wasn't checked on a board.
# A `*` in RTL becomes MULT9X9, MULT18X18 or MULT36X36 with no registers inside, which these
# cover. The other setups listed (registers inside, the other cells) are checked the same way.
# A reset mode (MULT_RESET_MODE, ALU_RESET_MODE, PADD_RESET_MODE) left out counts as "SYNC".
# Only the multipliers yosys makes from a `*` leave it out, and they have no registers to reset.
# Every other DSP cell has it: synthesis writes all of their parameters, defaults ("SYNC")
# included.
SYNC_DSP = {'MULT_RESET_MODE': ['SYNC']}
ZERO = lambda bits: '0' * bits


def dsp(defaults, checked):
    """-> a CELLS entry: both flows take the setups in `checked`."""
    return {'defaults': defaults, 'simulated': checked, 'timed': checked}


# MULT9X9, MULT18X18: any registers but SOA_REG, the shift chain off. (A signed multiply also
# needs its sign registers: see SIGNED_MULT below.)
def multiplier(bits):
    return dsp({'AREG': 0, 'BREG': 0, 'OUT_REG': 0, 'PIPE_REG': 0, 'ASIGN_REG': 0, 'BSIGN_REG': 0,
                'SOA_REG': 0, 'MULT_RESET_MODE': 'SYNC'},
               [{**SYNC_DSP, 'SOA_REG': [0],
                 'tied': {'ASEL': '0', 'BSEL': '0', 'SIA': ZERO(bits), 'SIB': ZERO(bits)}}])


# MULT36X36: any registers but its output register (OUT0_REG, OUT1_REG), which the open tools
# build for only 18 of its 72 bits.
MULT36 = dsp({'AREG': 0, 'BREG': 0, 'OUT0_REG': 0, 'OUT1_REG': 0, 'PIPE_REG': 0, 'ASIGN_REG': 0,
              'BSIGN_REG': 0, 'MULT_RESET_MODE': 'SYNC'},
             [{**SYNC_DSP, 'OUT0_REG': [0], 'OUT1_REG': [0]}])
DSP_DEFAULTS = {'AREG': 0, 'BREG': 0, 'CREG': 0, 'DREG': 0, 'DSIGN_REG': 0, 'ASIGN_REG': 0,
                'BSIGN_REG': 0, 'ACCLOAD_REG0': 0, 'ACCLOAD_REG1': 0, 'PIPE_REG': 0, 'OUT_REG': 0,
                'SOA_REG': 0, 'MULTALU18X18_MODE': 0, 'MULTALU36X18_MODE': 0,
                'MULTADDALU18X18_MODE': 0, 'ALUD_MODE': 0, 'SOREG': 0, 'MULT_RESET_MODE': 'SYNC',
                'ALU_RESET_MODE': 'SYNC', 'PADD_RESET_MODE': 'SYNC', 'BSEL_MODE': 1}
# MULTALU18X18: the output register on, and only the sign registers and PIPE_REG besides
# (PIPE_REG not in mode 2).
MULTALU18 = {**SYNC_DSP, 'OUT_REG': [1], 'AREG': [0], 'BREG': [0], 'CREG': [0], 'DREG': [0],
             'DSIGN_REG': [0], 'ACCLOAD_REG0': [0], 'ACCLOAD_REG1': [0],
             'tied': {'CASI': ZERO(55)}}
# MULTALU36X18 and MULTADDALU18X18: the output register on; in mode 0, no ACCLOAD registers.
NO_ACCLOAD = {'ACCLOAD_REG0': [0], 'ACCLOAD_REG1': [0]}
MULTALU36 = {**SYNC_DSP, 'OUT_REG': [1], 'tied': {'CASI': ZERO(55)}}
# MULTADDALU18X18's ASEL[1]/BSEL[1] = 1 takes A1/B1 from the A0/B0 registers (inside the cell);
# ASEL[0]/BSEL[0] = 1 takes A0/B0 from the shift chain.
MULTADDALU = [{**SYNC_DSP, 'OUT_REG': [1], 'SOA_REG': [0],
               'tied': {'CASI': ZERO(55), 'SIA': ZERO(18), 'SIB': ZERO(18), 'ASEL': asel,
                        'BSEL': bsel}}
              for asel in ('00', '10') for bsel in ('00', '10')]


# PADD9, PADD18: B from the B input (BSEL_MODE 0; the default, 1, is the shift chain, which the
# open tools build differently), BREG on (it doesn't place without), A not from the shift chain.
def padd(bits):
    return dsp(DSP_DEFAULTS,
               [{'BREG': [1], 'BSEL_MODE': [0], 'SOREG': [0], 'PADD_RESET_MODE': ['SYNC'],
                 'tied': {'ASEL': '0', 'SI': ZERO(bits), 'SBI': ZERO(bits)}}])


# The block RAM. Both flows take the same block RAM setups: those whose model
# (scripts/gowin_bram_sim.v) has been checked against the RTL and that were also checked on a
# real board. That is what yosys makes from a memory in RTL: read straight out (READ_MODE 0, no
# output register), always selected (block select 0, BLKSEL pins tied to 0), the write modes
# yosys uses, at the widths below. At some widths the board checked only memories with no reset
# on the read register (its reset pins tied to 0) or no enable on the whole memory (its clock
# enable CE tied to 1).
#
# Both flows take a two-port block RAM only with its two ports the same width. With different
# widths (a memory written a byte at a time and read a word at a time, say) the board gives
# wrong data where a read and a write meet in the same word, and yosys builds some of them
# wrong.
#
# Both flows take a reset on the read register only as a synchronous one (RESET_MODE "SYNC").
# An asynchronous one simulates right, and both boards ran some clean, but fmax.py has no delay
# for it (its delays are for a synchronous reset, or none: see BLOCK_RAM_CLOCK_TO_OUT there).
# A block RAM whose reset pins are all tied to 0 never resets, so its RESET_MODE doesn't
# matter: it counts as the default, "SYNC" (yosys writes "ASYNC" on a memory with no reset at
# all). (A reset tied to 1 resets all the time, so its mode still counts.)
RESET_PINS = ('RESET', 'RESETA', 'RESETB')
SYNC = {'RESET_MODE': ['SYNC']}
NO_RESET = {'RESET': '0'}  # tied pins: no reset on the read register

# Block RAM ports narrower than 4 bits give wrong, or changing, data on one of our boards, so both
# flows refuse them on every kind of block RAM. (yosys splits a memory deeper than 4,096 words
# into ports 1 or 2 bits wide, so a deep memory gets them too.)
NARROWEST = 4


def block_ram(defaults, checked):
    """-> a CELLS entry: both flows take the setups in `checked`, with a synchronous reset only."""
    checked = [{**config, **SYNC} for config in checked]
    return {'defaults': defaults, 'simulated': checked, 'timed': checked}


# A single port (SP, SPX9): one port, which writes and reads.
SINGLE = {'READ_MODE': [0], 'BLK_SEL': [0], 'WRITE_MODE': [0, 1, 2], 'tied': {'BLKSEL': '000'}}
SINGLE_DEFAULTS = {'READ_MODE': 0, 'BLK_SEL': 0, 'WRITE_MODE': 0, 'RESET_MODE': 'SYNC'}


def single_port(width, checked):
    """checked: [(widths, pins that must be tied there, other limits)], the setups the board
    checked. 'Other limits' narrows the parameters (say, only some write modes). Put the setups
    with tied pins first: a refusal names the first of the closest setups."""
    return block_ram({**SINGLE_DEFAULTS, 'BIT_WIDTH': width},
                     [{**SINGLE, **limits, 'BIT_WIDTH': widths,
                       'tied': {**SINGLE['tied'], **tied}} for widths, tied, limits in checked])


# A simple dual port (SDPB, SDPX9B): port A writes, port B reads.
SIMPLE_DUAL = {'READ_MODE': [0], 'BLK_SEL_0': [0], 'BLK_SEL_1': [0],
               'tied': {'BLKSELA': '000', 'BLKSELB': '000'}}
SIMPLE_DUAL_DEFAULTS = {'READ_MODE': 0, 'BLK_SEL_0': 0, 'BLK_SEL_1': 0, 'RESET_MODE': 'SYNC'}


def simple_dual_port(width, checked):
    """checked: the widths the board checked (both ports that wide). With none, one setup that
    takes no width, so that a refusal still says what's wrong with the widths."""
    return block_ram({**SIMPLE_DUAL_DEFAULTS, 'BIT_WIDTH_0': width, 'BIT_WIDTH_1': width},
                     [{**SIMPLE_DUAL, 'BIT_WIDTH_0': w, 'BIT_WIDTH_1': w}
                      for w in ([[w] for w in checked] or [[]])])


# A dual port (DPB, DPX9B): each port both writes and reads. yosys always writes WRITE_MODE 1
# (write-through) on both ports, and both flows take only that.
DUAL = {'READ_MODE0': [0], 'READ_MODE1': [0], 'BLK_SEL_0': [0], 'BLK_SEL_1': [0],
        'WRITE_MODE0': [1], 'WRITE_MODE1': [1], 'tied': {'BLKSELA': '000', 'BLKSELB': '000'}}
DUAL_DEFAULTS = {'READ_MODE0': 0, 'READ_MODE1': 0, 'BLK_SEL_0': 0, 'BLK_SEL_1': 0,
                 'WRITE_MODE0': 0, 'WRITE_MODE1': 0, 'RESET_MODE': 'SYNC'}


def dual_port(width, checked):
    """checked: [(width, pins that must be tied there)], the setups the board checked (both
    ports that wide)."""
    return block_ram({**DUAL_DEFAULTS, 'BIT_WIDTH_0': width, 'BIT_WIDTH_1': width},
                     [{**DUAL, 'BIT_WIDTH_0': [w], 'BIT_WIDTH_1': [w],
                       'tied': {**DUAL['tied'], **tied}} for w, tied in checked])


# How a block RAM's ports write, which the parameters don't show: both flows refuse three ways
# that the board gets wrong.
# - Per-byte writes. A port 16 or 18 bits wide takes its byte enables on its two lowest address
#   pins, and one 32 or 36 bits wide on its four lowest. If those pins carry different signals,
#   the port writes single bytes, and on the board a byte that isn't written can still take the
#   data written in the cycle before. Whole-word writes (those pins all on one signal, or tied
#   to a constant) are fine.
#   A memory 19 to 27 bits wide fills only three of a 36-bit port's four bytes. yosys ties the
#   top byte's enable to 0 and puts the other three on the write enable. That is a whole-word
#   write too, but it is taken only where TIED_OFF_LANES lists it (see there).
# - A dual port (DPB, DPX9B) where both ports write: that needs write mode 1, which the open
#   tools never put in the bitstream.
# - A byte lane whose enable is tied to 0 but that holds data: data on its DI bits (any kind),
#   or initial contents in the kinds of block RAM that can write such a lane anyway
#   (WRITES_TIED_OFF_LANES).
# kind -> [(address pins, write enable pin, width parameter, data input pins)] for each port
# that can write.
WRITE_PORTS = {
    'SP': [('AD', 'WRE', 'BIT_WIDTH', 'DI')],
    'SPX9': [('AD', 'WRE', 'BIT_WIDTH', 'DI')],
    'SDPB': [('ADA', 'CEA', 'BIT_WIDTH_0', 'DI')],
    'SDPX9B': [('ADA', 'CEA', 'BIT_WIDTH_0', 'DI')],
    'DPB': [('ADA', 'WREA', 'BIT_WIDTH_0', 'DIA'), ('ADB', 'WREB', 'BIT_WIDTH_1', 'DIB')],
    'DPX9B': [('ADA', 'WREA', 'BIT_WIDTH_0', 'DIA'), ('ADB', 'WREB', 'BIT_WIDTH_1', 'DIB')],
}
BYTE_ENABLES = {16: 2, 18: 2, 32: 4, 36: 4}  # port width -> how many byte-enable pins
# The kinds of block RAM that can write a byte lane whose enable is tied to 0: on a board, the
# first time a design is loaded after another design used that block RAM as 18 bits wide, a
# write can write every lane, taking the lane's bits from the data input (DI) (both boards; the
# same with Gowin's own tools, so it is the chip). Both flows take a tied-off lane in these
# kinds only if it holds nothing: all 0 in its initial contents (INIT_RAM_00 to INIT_RAM_3F),
# and its DI bits tied to 0 or not connected. Such a lane stays 0 even if a write takes it,
# which is what the model reads. Not connected is what synthesis leaves on the DI bits of an
# unused lane (yosys writes them as x), and the tools build those as 0: on the board, a lane
# written this way reads back 0. (In the unused bytes of a memory narrower than its block RAM
# nothing reads those bits anyway.) A block RAM that never writes (its write enable tied to 0)
# keeps its initial contents everywhere: a ROM.
WRITES_TIED_OFF_LANES = {'SDPX9B'}
# The messages. Each says what's wrong in terms of the memory in your RTL, then what to change.
# Every piece of advice in them was checked: written as RTL, synthesized as `just synthesize`
# does, and accepted by this script.
DISTRIBUTED = 'put (* ram_style = "distributed" *) on its declaration'
PER_BYTE = ('is written one byte at a time (part of a word), which the FPGA\'s block RAM can\'t '
            'do reliably. Make it one memory per byte instead (each 8 bits wide, with its own '
            f'write enable), or {DISTRIBUTED}')
# Every pattern of byte enables with some tied to 0 (the rest on one write enable) that both
# flows take: those both of the course's boards ran. yosys makes them
# from a memory whose width doesn't fill its block RAM ports: the bytes no bit of the memory
# goes in have their enables tied to 0, and are never written. (A byte the RTL never writes but
# reads, `m[a][23:0] <= d` with initial contents in [31:24], gets the same wiring: see
# TIED_OFF_INIT_RTL.)
# Each entry: (kind, the writing port's address pins, pattern) -> the write modes (WRITE_MODE)
# the board ran it with, or None for any the kind takes. The pattern has one digit per byte
# enable, lowest first: 1 = on the write enable, 0 = tied to 0.
TIED_OFF_LANES = {
    # A 36-bit port with its top byte unused: a memory 19 to 27 bits wide, say.
    ('SDPX9B', 'ADA', '1110'): None,
    ('SPX9', 'AD', '1110'): {0, 1},
    # Two bytes unused: the block RAM for the bits left over from a memory 46 to 54 bits wide.
    ('SDPX9B', 'ADA', '1100'): None,
    ('SPX9', 'AD', '1100'): {0, 1},
    # Three bytes unused: the same, 37 to 45 bits wide.
    ('SDPX9B', 'ADA', '1000'): None,
    ('SPX9', 'AD', '1000'): {0, 1},
    # An 18-bit port with its top byte unused: the bits left over from a memory 1,024 words deep
    # and 19 to 27 bits wide (two 18-bit ports), or a 1,024 x 16 memory written only in [7:0].
    # DPX9B only with port A writing (B only reads).
    ('DPX9B', 'ADA', '10'): None,
    ('SPX9', 'AD', '10'): {0, 1},
}
# A block RAM that never writes (its write enables tied to 0) but holds data (initial contents
# not all 0): what synthesis makes from a ROM (a memory with initial contents that is never
# written), or from the bits of a wider memory that are never written. Both boards ran these
# clean in every write mode and with every read (a reset, an enable, both, or none), but for
# the ones NOT_ON_BOTH_BOARDS lists. (A DPB or DPX9B: a reset or an enable only on both ports
# alike, TWO_PORTS.)
#
# Setups both flows refuse because they haven't been run clean on both of the course's boards.
# Each: (kind, port width, what,
# read_controls()), where `what` is
# - 'whole words': a block RAM that writes, with no byte enable tied to 0;
# - 'ROM': a block RAM that never writes but holds data (initial contents not all 0);
# - 'never written': a block RAM that never writes and holds nothing (all 0).
# In a single port, `what` can end in ', write mode N' (WRITE_MODE): then only that write mode
# is refused. Each is marked with what the boards did. To take one once both boards ran it clean,
# delete it here.
BOTH_BROKEN = 'both boards got it wrong'
CE_FROM_LOGIC = 'both boards ran it clean, kept out with the SP_ENABLE fault'
NOT_RUN = 'no board ran it'
NOT_ON_BOTH_BOARDS = {
    # A memory up to 9 bits wide (SP 4 bits, SPX9 9 bits) read under an enable: logic drives CE,
    # the open-tool fault SP_ENABLE describes. These stay refused even when OPEN_TOOL_FAULTS is
    # 'warn', which takes that fault only as both boards ran it (writing, with no reset). Both
    # boards read wrong data from a ROM read this way, and from a written one with a read reset
    # as well. Never written (all 0) they read
    # right, but nothing reads a block RAM that holds nothing.
    **{(kind, width, what, controls): BOTH_BROKEN
       for kind, width in (('SP', 4), ('SPX9', 9))
       for what, controls in (('ROM', 'enable'), ('ROM', 'reset+enable'),
                              ('whole words', 'reset+enable'))},
    **{(kind, width, 'never written', controls): CE_FROM_LOGIC
       for kind, width in (('SP', 4), ('SPX9', 9)) for controls in ('enable', 'reset+enable')},
    # (Refused anyway as READ_FIRST, unless OPEN_TOOL_FAULTS is 'warn': both boards ran it only
    # with no enable.)
    ('SPX9', 36, 'whole words, write mode 2', 'enable'): NOT_RUN,
    # Never written and all 0 in write mode 2 with a reset: both boards ran it only as a ROM
    # (holding data), and with no reset. (Nothing reads a block RAM that holds nothing.)
    ('SPX9', 36, 'never written, write mode 2', 'reset'): NOT_RUN,
    ('SPX9', 36, 'never written, write mode 2', 'reset+enable'): NOT_RUN,
}
# A block RAM that writes, with initial contents (not all 0) in the bits it writes: until a write
# reaches them, reads give the bitstream's contents. Both boards ran that clean only in these
# setups: (kind, port width, 'whole words' or a TIED_OFF_LANES pattern, read_controls()) -> the
# write modes (WRITE_MODE, single ports) or None. Any other is refused (INITIAL_RTL). All-0
# initial contents (or none) are taken wherever the setup itself is.
# A pattern with ' holding data' is one whose tied-off lanes also have initial contents (bits the
# RTL never writes, `m[a][23:0] <= d`): both boards ran that with data in the written bits only
# with a plain read.
INITIAL_DATA = {
    ('SDPX9B', 36, 'whole words', ''): None,
    ('SDPX9B', 36, '1110', ''): None,
    ('SDPX9B', 36, '1110', 'enable'): None,
    ('SDPX9B', 36, '1110', 'reset'): None,
    ('SDPX9B', 36, '1100', ''): None,
    ('SDPX9B', 36, '1000', ''): None,
    ('DPX9B', 18, 'whole words', ''): None,
    ('DPX9B', 18, '10', ''): None,
    ('DPX9B', 9, 'whole words', 'reset'): None,
    ('DPB', 4, 'whole words', 'reset'): None,
    ('SPX9', 36, 'whole words', ''): {0, 1},
    ('SPX9', 36, 'whole words', 'reset'): {0, 1},
    ('SPX9', 36, '1110', ''): {0, 1},
    ('SPX9', 36, '1110', 'enable'): {0, 1},
    ('SPX9', 36, '1100', ''): {0, 1},
    ('SPX9', 36, '1000', ''): {0, 1},
    ('SPX9', 18, 'whole words', ''): {0, 1},
    ('SPX9', 18, '10', ''): {0, 1},
    ('SPX9', 9, 'whole words', 'reset'): {0, 1, 2},
    ('DPX9B', 18, '10 holding data', ''): None,
    ('SPX9', 36, '1110 holding data', ''): {0, 1},
    ('SPX9', 36, '1100 holding data', ''): {0, 1},
    ('SPX9', 36, '1000 holding data', ''): {0, 1},
    ('SPX9', 18, '10 holding data', ''): {0, 1},
}
# The messages for any other byte enables tied to 0, in a block RAM made from a memory in the
# RTL. In the RTL's terms there are two ways to get one (checked with yosys, 10 to 72 bits wide,
# 32 to 4,096 words deep):
# - A pattern TIED_OFF_LANES lists, in a single port that reads out the old word in a cycle it
#   writes (WRITE_MODE 2), which no board ran that way: a memory whose width doesn't fill its
#   block RAMs (19 to 27 bits wide, or 1,024 words deep and 19-27, 37-45 or 55-63 bits wide).
#   At 36 bits that is also READ_FIRST (below), which says it all, so only READ_FIRST is given.
# - Any other pattern: a byte lane below one that is written is tied off. Padding only ever
#   ties off the top lanes, so these come from a memory written only in part (`m[a][31:8] <=
#   d`): its bits that are never written get byte lanes of their own, with their enables tied
#   to 0.
# (A memory 9 to 18 bits wide goes in ports of 9 or 18 bits whose byte enables are all on its
# write enable, or, at 2,048 words or more, in ports with none, or in LUT RAM.)
OLD_WORD_BYTES_OFF_RTL = ('reads out the old word in a cycle it writes (`if (we) m[a] <= d; q <= '
                          'm[a];`), and synthesis puts some of its bits in a block RAM that is '
                          'only partly written (some of its byte enables tied to 0), which '
                          'hasn\'t been checked on a board in that mode. Read out the new word '
                          'instead (`if (we) begin m[a] <= d; q <= d; end else q <= m[a];`){split}, '
                          f'or {DISTRIBUTED}. Adding bits that are never read doesn\'t help: '
                          'synthesis removes them [{wiring}]')
PARTLY_WRITTEN_RTL = ('is written only in part (`m[a][31:8] <= d`, say): synthesis puts the bits '
                      'that are never written in byte lanes of a block RAM whose enables are tied '
                      'to 0, in a pattern that hasn\'t been checked on a board. Put the bits that '
                      'are never written in a memory of their own, or write whole words, or '
                      f'{DISTRIBUTED} [{{wiring}}]')
# Byte enables tied to 0 in a pattern TIED_OFF_LANES doesn't list.
SOME_BYTES_OFF = ('has some of its byte enables ({pins}) tied to 0, which hasn\'t been checked '
                  'on a board. Only a block RAM written by name can be set up like this: '
                  'connect all of {pins} to the write enable')
# A tied-off lane that holds data, in a kind that can write it anyway (WRITES_TIED_OFF_LANES).
# Plain RTL gets here with a memory that has initial contents in bits it never writes, read at
# another address (`m[a][23:0] <= d` with an `initial` block filling all 32 bits): those bits
# share a block RAM with bits that are written. (Bits never written that get a block RAM of
# their own, such as the upper half of a 64-bit memory written only in [31:0], are fine: that
# block RAM never writes.)
TIED_OFF_INIT_RTL = ('has initial contents in bits that are never written, in a block RAM that '
                     'is written (a memory read and written at different addresses): on a '
                     'board, a write can overwrite those bits the first time after the design is '
                     'loaded. Put the bits that are never written in a memory of their own, or '
                     f'{DISTRIBUTED}, or write whole words, or leave those bits without initial '
                     'contents [{wiring}]')
TIED_OFF_DATA = ('has byte lanes whose enables are tied to 0 ({wiring}) that hold data: initial '
                 'contents (INIT_RAM_00 to INIT_RAM_3F) or a data input (DI) not tied to 0. A '
                 'board can get that wrong (a write can still write those lanes the first time '
                 'after the design is loaded). Only a block RAM written by name can be set up '
                 'like this: tie those lanes\' DI bits to 0 and make their initial contents 0, '
                 'or connect {pins} to the write enable')
# What a block RAM's read has besides its address (read_controls()), in the messages' words.
CONTROL_WORDS = {'reset': 'a reset (`if (reset) q <= 0; else q <= m[a];`)',
                 'async reset': 'an asynchronous reset (`always_ff @(posedge clk or ...)`)',
                 'enable': 'an enable (`if (en) q <= m[a];`)'}
READ_EVERY_CLOCK = ('Read it on every clock, with no reset and no enable (`q <= m[a];`; to keep q '
                    'the same, keep a the same)')
# The messages for NOT_ON_BOTH_BOARDS.
NOT_YET = 'which hasn\'t been run clean on both of the course\'s boards yet'
ROM_READ_RTL = ('is never written and has initial contents (a ROM, or bits of a memory that are '
                f'never written), and its read has {{controls}}, {NOT_YET}. {READ_EVERY_CLOCK} '
                '[{setting}]')
ROM_BY_NAME = (f'never writes and has initial contents, set up in a way {NOT_YET} ({{setting}}). '
               'Only a block RAM written by name can be set up like this: tie its reset pins to 0 '
               'and its clock enable to 1')
# The advice to split a memory, which OLD_WORD_BYTES_OFF_RTL gives only where it works:
# split_works().
SPLIT = ', or split it into memories each 9 to 18 bits wide (a 20-bit one into two of 10 bits)'
WORDS_READ_RTL = ('has a read set up in a way, for a memory this wide and written this way, '
                  f'{NOT_YET}: its read has {{controls}}. {READ_EVERY_CLOCK}, or {DISTRIBUTED} '
                  '[{setting}]')
WORDS_READ_BY_NAME = (f'has a read set up in a way {NOT_YET} ({{setting}}). Only a block RAM '
                      'written by name can be set up like this: tie its reset pins to 0 and its '
                      'clock enable to 1')
INITIAL_RTL = ('has initial contents (not all 0) in bits it writes, read before they are written, in '
               f'a block RAM set up in a way {NOT_YET} with initial contents ({{setting}}). Give it '
               f'no initial contents (or all 0), or {DISTRIBUTED}')
INITIAL_BY_NAME = ('has initial contents (INIT_RAM_00 to INIT_RAM_3F, not all 0) in byte lanes it '
                   f'writes, set up in a way {NOT_YET} with initial contents ({{setting}}). Only a '
                   'block RAM written by name can be set up like this: make its initial contents 0')
BOTH_WRITE = ('is written through both of its ports, which the FPGA\'s block RAM gets wrong '
              'with these tools. Only a block RAM written by name can be set up like this: '
              'tie one port\'s write enable (WREA or WREB) to 0')
# Synthesis writes a two-port block RAM through port A and reads it through port B, with port
# A's reset (RESETA) tied to 0 and, where CEA isn't the write enable (DPB, DPX9B), its clock
# enable tied to 1. A block RAM that writes takes a read reset or enable on port B only (RESETB,
# CEB): port A's not tied off is refused (PORT_A_CONTROLS). A DPB or DPX9B that never writes (on
# either port) takes a read reset or enable only as yosys wires a ROM read at two addresses whose
# two reads share one reset and one enable: both ports' reset on one signal and both ports'
# enable on one signal (same_controls()), whatever its contents. Controls on one port only, or
# different on the two (`if (en) q1 <= m[a1]; q2 <= m[a2];`), are refused: TWO_READS_RTL, or
# TWO_PORT_ROM_BY_NAME.
TWO_PORTS = ('SDPB', 'SDPX9B', 'DPB', 'DPX9B')
PORT_A_CONTROLS = ('doesn\'t tie off its port A\'s read reset or enable ({setting}), which hasn\'t '
                   'been checked on a board. Only a block RAM written by name can be set up like '
                   'this: tie RESETA to 0 and (on DPB and DPX9B) CEA to 1, and put the read\'s reset '
                   'and enable on port B (RESETB, CEB)')
# The same, for a DPB or DPX9B made from RTL that never writes: a ROM read at two addresses whose
# reads have different resets or enables (`if (en) q1 <= m[a1]; q2 <= m[a2];`), or bits a memory
# never writes read with a reset or an enable on one port only.
TWO_READS_RTL = ('has bits that are never written (a ROM read at two addresses, or bits a memory '
                 'never writes) in a block RAM whose two ports don\'t share one read reset and one '
                 'read enable, which hasn\'t been checked on a board. For a ROM read at two '
                 'addresses, read both under the same reset and the same enable (`if (rst) ... '
                 'else if (en) begin q1 <= m[a1]; q2 <= m[a2]; end`), or with neither; otherwise '
                 'read it with no reset and no enable (`q <= m[a];`) [{setting}]')
# The same, for any other DPB or DPX9B that never writes, with a read reset or enable not tied
# off.
TWO_PORT_ROM_BY_NAME = ('never writes, and doesn\'t tie off its read reset or enable ({setting}), '
                        'which hasn\'t been checked on a board in a two-port block RAM written by '
                        'name. Only a block RAM written by name can be set up like this: tie RESETA '
                        'and RESETB to 0, and CEA and CEB to 1')
# Synthesis writes a two-port block RAM (DPB, DPX9B) through its port A. No board ran one that
# writes through port B only.
PORT_B_WRITES = ('writes through its port B only, which hasn\'t been checked on a board. Only a '
                 'block RAM written by name can be set up like this: write through port A '
                 '(WREA, ADA, DIA) and read through port B, with WREB tied to 0')
# Synthesis ties every block RAM's output register clock enable (OCE; OCEA and OCEB on DPB and
# DPX9B) to 1. No board case drove one from logic, tied one to 0 or left one unconnected.
OUTPUT_ENABLES = {'SP': ('OCE',), 'SPX9': ('OCE',), 'SDPB': ('OCE',), 'SDPX9B': ('OCE',),
                  'DPB': ('OCEA', 'OCEB'), 'DPX9B': ('OCEA', 'OCEB')}
OUTPUT_ENABLE = ('doesn\'t tie its {pins} (output register clock enable) to 1, which hasn\'t been '
                 'checked on a board. Only a block RAM written by name can be set up like this: '
                 'tie {pins} to 1, as synthesis does')


def from_memory(cell):
    """Did synthesis make this block RAM from a memory in the RTL?
    Then yosys's own memory mapping file is where the netlist says it comes from."""
    return 'brams_map.v' in cell.get('attributes', {}).get('src', '')


def initial_lanes(cell, width, lanes):
    """-> do the byte lanes tied to 0 (lanes: one per byte enable, lowest first, '0' = tied to
    0) of a block RAM port `width` bits wide have any 1 in their initial contents?
    INIT_RAM_00 to INIT_RAM_3F (each 288 bits, written as binary digits, most significant first)
    are the memory's bits in order: INIT_RAM_00's bit 0 is bit 0. Word w of the port is bits
    w * width up, and its byte i is that word's bits 9 * i to 9 * i + 8 (9-bit bytes: the X9
    cells, which are the only ones that take a tied-off lane)."""
    bits = ''.join(cell['parameters'].get(f'INIT_RAM_{n:02X}', '0').rjust(288, '0')[::-1]
                   for n in range(64))
    return any('1' in bits[start + 9 * i:start + 9 * i + 9]
               for start in range(0, len(bits), width)
               for i, lane in enumerate(lanes) if lane == '0')


def read_controls(kind, cell, values, constant):
    """-> what a block RAM's read has besides its address, in a word: 'reset' (a synchronous
    reset on the register it is read into: a reset pin not tied to 0), 'async reset', 'enable'
    (a clock enable that isn't a write enable, not tied to 1), both joined by '+'
    ('reset+enable'), or '' for nothing. Only the reading port's pins count: RESET and CE on a
    single port, RESETB and CEB on a two-port block RAM (port A's: port_a_controls())."""
    two = kind in TWO_PORTS
    resets = [constant.get(bit, bit) for pin in (('RESETB',) if two else ('RESET',))
              for bit in cell['connections'].get(pin, [])]
    enables = [constant.get(bit, bit) for pin in (('CEB',) if two else ('CE',))
               for bit in cell['connections'].get(pin, [])]
    words = []
    if set(resets) - {'0'}:
        words.append('reset' if values.get('RESET_MODE', 'SYNC') == 'SYNC' else 'async reset')
    if set(enables) - {'1'}:
        words.append('enable')
    return '+'.join(words)


def split_works(kind, mode, controls):
    """Would a memory split into memories each 9 to 18 bits wide (SPLIT), written in the same write
    mode (`mode`, a single port's) and read the same way (`controls`, read_controls()'s word), be
    taken? Each such memory fills a 9- or 18-bit port (SPX9 for a single port, DPX9B for a
    two-address one), whole words. Not with an asynchronous reset (neither flow takes one), nor
    with an enable on a single port (at 9 bits an open-tool fault, SP_ENABLE), nor where
    NOT_ON_BOTH_BOARDS refuses either width."""
    if 'async' in controls or (kind == 'SPX9' and 'enable' in controls):
        return False
    target = 'SPX9' if kind == 'SPX9' else 'DPX9B'
    return not any(not_yet(target, width, 'whole words', mode, controls) for width in (9, 18))


def in_words(controls):
    """-> read_controls()'s word, as the messages say it."""
    return ' and '.join(CONTROL_WORDS[word] for word in controls.split('+'))


def never_written(kind, cell, values, constant, defaults):
    """-> [what's wrong] with a block RAM that never writes but holds data, read in a way
    NOT_ON_BOTH_BOARDS lists."""
    ports = WRITE_PORTS.get(kind, [])
    if not ports or not all(never_writes(cell, values, constant, defaults, port) for port in ports):
        return []  # not a block RAM, or it writes
    if not any('1' in cell['parameters'].get(f'INIT_RAM_{n:02X}', '') for n in range(64)):
        return []  # no data: it reads 0, as the model does
    width = values.get(ports[0][2], defaults.get(ports[0][2]))
    mode = values.get('WRITE_MODE', defaults.get('WRITE_MODE'))
    controls = read_controls(kind, cell, values, constant)
    if (kind, width, 'ROM', controls) not in NOT_ON_BOTH_BOARDS:
        return []
    setting = f'WRITE_MODE={mode}, read: {controls}'
    if from_memory(cell):
        return [ROM_READ_RTL.format(controls=in_words(controls), setting=setting)]
    return [ROM_BY_NAME.format(setting=setting)]


def write_enable_off(cell, enable, constant):
    """Is a write enable tied to 0, x (which the tools build as 0) or left unconnected?"""
    return all(constant.get(bit, bit) in ('0', 'x')
               for bit in cell['connections'].get(enable, ['0']))


def byte_enables(cell, address, count, constant):
    """-> a port's `count` byte-enable pins (its lowest address pins), lowest first: each one's
    constant ('0', '1'; x counts as '0', as the tools build it) or the signal on it."""
    return ['0' if constant.get(bit, bit) == 'x' else constant.get(bit, bit)
            for bit in cell['connections'].get(address, [])[:count]]


def never_writes(cell, values, constant, defaults, port):
    """Does a write port (a WRITE_PORTS entry) never write: its write enable off, or every one of
    its byte enables tied to 0?"""
    address, enable, width, _ = port
    count = BYTE_ENABLES.get(values.get(width, defaults.get(width)), 0)
    lanes = byte_enables(cell, address, count, constant)
    return write_enable_off(cell, enable, constant) or (count > 0 and set(lanes) == {'0'})


def not_yet(kind, width, what, mode, controls):
    """Does NOT_ON_BOTH_BOARDS list this setup, for every write mode or for this one (`mode`)?"""
    return ((kind, width, what, controls) in NOT_ON_BOTH_BOARDS
            or (kind, width, f'{what}, write mode {mode}', controls) in NOT_ON_BOTH_BOARDS)


def words_read(kind, cell, values, constant, defaults):
    """-> [what's wrong] with a block RAM that writes whole words (no byte enable tied to 0), or
    that never writes and holds nothing, read in a way NOT_ON_BOTH_BOARDS lists."""
    ports = WRITE_PORTS.get(kind, [])
    if not ports:
        return []  # not a block RAM
    writing = [port for port in ports if not never_writes(cell, values, constant, defaults, port)]
    for address, _, width, _ in writing:
        count = BYTE_ENABLES.get(values.get(width, defaults.get(width)), 0)
        if '0' in byte_enables(cell, address, count, constant):
            return []  # byte lanes tied off: see how_it_writes()
    holds_data = any('1' in cell['parameters'].get(f'INIT_RAM_{n:02X}', '') for n in range(64))
    if not writing and holds_data:
        return []  # a ROM: see never_written()
    what = 'whole words' if writing else 'never written'
    width = values.get(ports[0][2], defaults.get(ports[0][2]))
    mode = values.get('WRITE_MODE', defaults.get('WRITE_MODE'))
    controls = read_controls(kind, cell, values, constant)
    if not not_yet(kind, width, what, mode, controls):
        return []
    setting = what + (f', WRITE_MODE={mode}' if mode is not None else '') + f', read: {controls}'
    if from_memory(cell):
        return [WORDS_READ_RTL.format(controls=in_words(controls), setting=setting)]
    return [WORDS_READ_BY_NAME.format(setting=setting)]


def port_a_controls(kind, cell, values, constant, defaults):
    """-> [what's wrong] with a two-port block RAM's read reset and enable, as both boards ran
    them (see TWO_PORTS). A DPB or DPX9B that never writes (on either port) takes a reset or enable
    not tied off only made from RTL, with port A's wired as port B's (same_controls()). Any other
    takes port B's alone: port A's reset (RESETA) not tied to 0, or (DPB, DPX9B: CEA isn't its
    write enable) its clock enable not tied to 1, is refused."""
    if kind not in TWO_PORTS:
        return []
    write_enables = {enable for _, enable, _, _ in WRITE_PORTS[kind]}
    port_a = untied(cell, constant, [pin for pin in ('RESETA', 'CEA') if pin not in write_enables])
    port_b = untied(cell, constant, ['RESETB', 'CEB'])
    rom = all(never_writes(cell, values, constant, defaults, port) for port in WRITE_PORTS[kind])
    if kind in ('DPB', 'DPX9B') and rom and (port_a or port_b):
        if not from_memory(cell):
            return [TWO_PORT_ROM_BY_NAME.format(setting=', '.join(port_a + port_b))]
        if same_controls(cell, constant):
            return []
        return [TWO_READS_RTL.format(setting=', '.join(port_a + port_b))]
    if port_a:
        return [PORT_A_CONTROLS.format(setting=', '.join(port_a))]
    return []


def untied(cell, constant, pins):
    """-> for each of a block RAM's read reset and clock enable `pins` not tied off (a reset to 0,
    a clock enable to 1; unconnected counts as tied off), what it is: e.g. 'CEA not tied to 1'."""
    off = {'RESETA': '0', 'RESETB': '0', 'CEA': '1', 'CEB': '1'}
    return [f'{pin} not tied to {off[pin]}' for pin in pins
            if any(constant.get(bit, bit) != off[pin] for bit in cell['connections'].get(pin, []))]


def same_controls(cell, constant):
    """Are a two-port block RAM's port A reset and clock enable wired as port B's: RESETA on the
    same signals (or constants) as RESETB, and CEA as CEB?"""
    def wiring(pin):
        return [constant.get(bit, bit) for bit in cell['connections'].get(pin, [])]
    return wiring('RESETA') == wiring('RESETB') and wiring('CEA') == wiring('CEB')


def output_enables(kind, cell, constant):
    """-> [what's wrong] with a block RAM whose output register clock enable (OCE, or OCEA and
    OCEB) isn't tied to 1: driven by logic, tied to 0 or x, or left unconnected."""
    pins = [pin for pin in OUTPUT_ENABLES.get(kind, ())
            if not cell['connections'].get(pin)
            or any(constant.get(bit, bit) != '1' for bit in cell['connections'][pin])]
    return [OUTPUT_ENABLE.format(pins=' and '.join(pins))] if pins else []


def written_with_data(kind, cell, values, constant, defaults):
    """-> [what's wrong] with a block RAM port that writes and has initial contents (not all 0) in
    the bits it writes, set up in a way INITIAL_DATA doesn't list."""
    result = []
    for port in WRITE_PORTS.get(kind, []):
        address, _, width, _ = port
        if never_writes(cell, values, constant, defaults, port):
            continue
        port_width = values.get(width, defaults.get(width))
        lanes = byte_enables(cell, address, BYTE_ENABLES.get(port_width, 0), constant)
        pattern = ''.join('0' if lane == '0' else '1' for lane in lanes)
        if pattern:  # initial_lanes() looks at the lanes marked '0': here, the written ones
            data = initial_lanes(cell, port_width, ['0' if lane == '1' else '1' for lane in pattern])
        else:  # no byte enables: every bit is written
            data = any('1' in cell['parameters'].get(f'INIT_RAM_{n:02X}', '') for n in range(64))
        if not data:
            continue
        if '0' in pattern and (kind, address, pattern) not in TIED_OFF_LANES:
            continue  # refused for its byte enables already
        what = pattern if '0' in pattern else 'whole words'
        # The tied-off lanes have initial contents too. (WRITES_TIED_OFF_LANES's kinds are
        # refused for that already: how_it_writes().)
        if ('0' in pattern and kind not in WRITES_TIED_OFF_LANES
                and initial_lanes(cell, port_width, lanes)):
            what += ' holding data'
        mode = values.get('WRITE_MODE', defaults.get('WRITE_MODE'))
        controls = read_controls(kind, cell, values, constant)
        key = (kind, port_width, what, controls)
        if key in INITIAL_DATA and (INITIAL_DATA[key] is None or mode in INITIAL_DATA[key]):
            continue
        setting = what + (f', WRITE_MODE={mode}' if mode is not None else '') + \
            f', read: {controls or "plain"}'
        result.append((INITIAL_RTL if from_memory(cell) else INITIAL_BY_NAME).format(setting=setting))
    return result


def wiring_of(pins, lanes):
    """-> how a port's byte enables are wired, as the messages say it: `AD[3:0] = {0, we, ...}`,
    highest first."""
    names = {'0': '0', '1': '1'}
    return f"{pins} = {{{', '.join(names.get(lane, 'we') for lane in reversed(lanes))}}}"


def driven_lanes(cell, data, lanes, constant):
    """-> is any data input bit (pins `data`, bit 0 first) of the byte lanes tied to 0 driven by
    something other than 0 or nothing (x, z)? Byte i is bits 9 * i to 9 * i + 8."""
    bits = cell['connections'].get(data, [])
    return any(constant.get(bit, bit) not in ('0', 'x', 'z')
               for i, lane in enumerate(lanes) if lane == '0'
               for bit in bits[9 * i:9 * i + 9])


def how_it_writes(kind, cell, values, constant, defaults):
    """-> [what's wrong] with how a block RAM's ports write (see WRITE_PORTS)."""
    result = []
    writing = 0
    for address, enable, width, data in WRITE_PORTS.get(kind, []):
        if write_enable_off(cell, enable, constant):
            continue  # this port never writes
        port_width = values.get(width, defaults.get(width))
        count = BYTE_ENABLES.get(port_width, 0)
        pins = f'{address}[{count - 1}:0]'
        lanes = byte_enables(cell, address, count, constant)
        on = set(lanes) - {'0'}  # the signals on the byte enables not tied to 0
        pattern = ''.join('0' if lane == '0' else '1' for lane in lanes)
        writing += 1
        wiring = wiring_of(pins, lanes)
        modes = TIED_OFF_LANES.get((kind, address, pattern))
        mode = values.get('WRITE_MODE', defaults.get('WRITE_MODE'))
        some_off = '0' in pattern and '1' in pattern  # some byte enables tied to 0, not all
        if len(on) > 1:
            result.append(PER_BYTE)
        elif some_off and (kind, address, pattern) not in TIED_OFF_LANES:
            result.append(PARTLY_WRITTEN_RTL.format(wiring=wiring) if from_memory(cell)
                          else SOME_BYTES_OFF.format(pins=pins))
        elif some_off and modes is not None and mode not in modes:
            # A pattern the board ran, but not in this write mode (see OLD_WORD_BYTES_OFF_RTL).
            read_first = OPEN_TOOL_FAULTS == 'refuse' and READ_FIRST in open_tool_faults(
                kind, cell, values, constant)  # refused with READ_FIRST, which says it all
            if not from_memory(cell):
                result.append(SOME_BYTES_OFF.format(pins=pins))
            elif not read_first:
                split = split_works(kind, mode, read_controls(kind, cell, values, constant))
                result.append(OLD_WORD_BYTES_OFF_RTL.format(wiring=f'{wiring}, WRITE_MODE={mode}',
                                                            split=SPLIT if split else ''))
        elif '0' in pattern:
            # Tied-off lanes must hold nothing: no data on their DI bits (no board ran that, and
            # SDPX9B gets it wrong), and in WRITES_TIED_OFF_LANES's kinds no initial contents.
            initial = kind in WRITES_TIED_OFF_LANES and initial_lanes(cell, port_width, lanes)
            if initial and from_memory(cell):
                result.append(TIED_OFF_INIT_RTL.format(wiring=wiring))
            elif initial or driven_lanes(cell, data, lanes, constant):
                result.append(TIED_OFF_DATA.format(wiring=wiring, pins=f'all of {pins}'))
    if writing > 1:
        result.append(BOTH_WRITE)
    ports = WRITE_PORTS.get(kind, [])
    if (len(ports) == 2 and never_writes(cell, values, constant, defaults, ports[0])
            and not never_writes(cell, values, constant, defaults, ports[1])):
        result.append(PORT_B_WRITES)
    return result


# Every kind of cell the tools can handle: its parameters' defaults, and the configurations the
# gate-level simulation has a model for ('simulated') and fmax.py can time ('timed'). Any other
# kind of cell (pROM, clock and I/O blocks, ...) stops both.
CELLS = {
    **{kind: {'simulated': EVERY, 'timed': EVERY} for kind in LOGIC},
    **{kind: {'simulated': EVERY, 'timed': NONE} for kind in UNTIMED_LOGIC},
    'MULT9X9': multiplier(9),
    'MULT18X18': multiplier(18),
    'MULT36X36': MULT36,
    'MULTALU18X18': dsp(DSP_DEFAULTS, [{**MULTALU18, 'MULTALU18X18_MODE': [0, 1]},
                                       {**MULTALU18, 'MULTALU18X18_MODE': [2], 'PIPE_REG': [0]}]),
    'MULTALU36X18': dsp(DSP_DEFAULTS, [{**MULTALU36, **NO_ACCLOAD, 'MULTALU36X18_MODE': [0]},
                                       {**MULTALU36, 'MULTALU36X18_MODE': [1, 2]}]),
    'MULTADDALU18X18': dsp(DSP_DEFAULTS,
                           [{**c, **NO_ACCLOAD, 'MULTADDALU18X18_MODE': [0]} for c in MULTADDALU]
                           + [{**c, 'MULTADDALU18X18_MODE': [1, 2]} for c in MULTADDALU]),
    'ALU54D': dsp(DSP_DEFAULTS, [{'ALU_RESET_MODE': ['SYNC'], 'tied': {'CASI': ZERO(55)}}]),
    'PADD9': padd(9),
    'PADD18': padd(18),
    # The setups the board checked. yosys makes SDPB only for ports of different widths, SDPX9B
    # only 36 bits wide, and DPB only 1, 2 or 4 bits wide (DPX9B for 5 to 18 bits).
    'SP': single_port(32, [([4], {}, {})]),
    # SPX9 36 bits wide: a reset on the read register only in write modes 0 and 1, or in a ROM
    # (WRE tied to 0) in any write mode: both boards ran a 36-bit ROM in write mode 2 with a
    # sync reset, with and without an enable.
    # (Listed after the other two, so that a written read-first port with a reset gets
    # READ_RESET, not "tie WRE to 0". An enable on the whole memory at 9 bits: see SP_ENABLE.)
    'SPX9': single_port(36, [([36], NO_RESET, {}), ([36], {}, {'WRITE_MODE': [0, 1]}),
                             ([36], {'WRE': '0'}, {}), ([9], {}, {}), ([18], {}, {})]),
    'SDPB': simple_dual_port(32, []),
    'SDPX9B': simple_dual_port(36, [36]),
    'DPB': dual_port(16, [(4, {})]),
    'DPX9B': dual_port(18, [(9, {}), (18, {})]),
}

# What's wrong with a kind of cell that isn't listed, or that has no configurations listed.
# (A tristate ('z), or a falling-edge or latched register, can make one; fmax.py stops on those
# first.)
NO_KIND = ('is a kind of FPGA cell that the course\'s tools don\'t accept (they have no checked model '
           'or timing for it). Write that part as ordinary logic instead')
# What's wrong with a cell whose settings differ from every configuration listed, by the
# parameter or pin that differs. Synthesis makes a block RAM from a memory in your RTL with any
# of the settings in RTL_MEANING (they come from how the memory is written), and these say what
# to change in the RTL. Every other setting gets BY_NAME.
NARROW = ('is put in block RAM ports narrower than 4 bits, which aren\'t reliable on every board '
          '(synthesis does that to a memory 1 or 2 bits wide, or more than 4,096 words deep). '
          f'Instead, {DISTRIBUTED}, or (if it is more than 4,096 words deep) split it into '
          'memories each at most 4,096 words deep')
READ_RESET = ('resets the register it is read into (`if (reset) q <= 0; else q <= m[a];`), which '
              'hasn\'t been checked on a board for a memory like this one. Take the reset out '
              f'(`q <= m[a];` on every clock), or {DISTRIBUTED}')
RTL_MEANING = {
    'NARROW': NARROW,
    'BIT_WIDTH': ('uses a port width that hasn\'t been checked on a board for this kind of block '
                  f'RAM. Instead, {DISTRIBUTED} (or, if you wrote this block RAM by name, give it '
                  'another width or use another kind)'),
    'BIT_WIDTH_0': ('is written and read in different widths (bytes in, words out, say), which '
                    'can\'t go in block RAM here. Make it several memories, each written and read '
                    f'in one width (one 8-bit memory per byte, say), or {DISTRIBUTED}'),
    'RESET': READ_RESET, 'RESETA': READ_RESET, 'RESETB': READ_RESET,
    'RESET_MODE': ('resets the register it is read into asynchronously (`always_ff @(posedge clk '
                   'or ...)`), which the course\'s tools don\'t accept for this memory. Make that '
                   'reset synchronous (`always_ff @(posedge clk `RESET_EDGE)`, as in the starter '
                   'code), or take it out (`q <= m[a];` on every clock)'),
}
RTL_MEANING['BIT_WIDTH_1'] = RTL_MEANING['BIT_WIDTH_0']
# All the settings of one cell that RTL_MEANING doesn't cover, on one line.
BY_NAME = ('is set up in a way the course\'s tools don\'t accept ({settings}). Only a cell written '
           'by name in your RTL can be set up like this: {fixes}')

# Setups that the gate-level simulation models right and fmax.py times right, but that come out
# wrong on a real board when the open-source tools build it, while the same cell built with
# Gowin's own tools works.
# OPEN_TOOL_FAULTS says what both flows do with them: 'refuse' (stop, as for any setup they
# can't take) or 'warn' (go on, and print a warning). (The course staff decide; 2026-12-03.)
OPEN_TOOL_FAULTS = 'refuse'
# Each fault: (what it is; what goes wrong on the board, and what to change). Each one was
# checked on a board with the same cell built both ways: the open-source tools' bitstream gives
# wrong data, and Gowin's gives what the simulation model does.
SIGNED_MULT = ('is a signed multiply of two numbers each 18 bits or narrower (`$signed(a) * '
               '$signed(b)`)',
               'A board built by the open-source tools gets the product wrong (it multiplies as if '
               'unsigned). Sign-extending the numbers yourself doesn\'t help: synthesis sees through '
               'it. Instead, multiply their absolute values unsigned, then give the product its sign. For '
               '16-bit a and b: `wire [15:0] abs_a = a[15] ? -a : a;` (abs_b the same), '
               '`wire [31:0] abs_p = abs_a * abs_b;`, then `p = (a[15] ^ b[15]) ? -abs_p : abs_p;`. '
               'A 32-bit by 32-bit multiply (as for MULS) is fine as it is')
READ_FIRST = ('is a single-port memory 19 to 36 bits wide that reads out the old word in a cycle '
              'it writes (`if (we) m[a] <= d; q <= m[a];`)',
              'A board built by the open-source tools reads wrong data from its upper 18 bits. '
              'Instead, read out the new word on a write (`if (we) begin m[a] <= d; q <= d; end '
              'else q <= m[a];`), or split it into two memories each at most 18 bits wide (two '
              f'16-bit halves, say), or read and write it at separate addresses, or {DISTRIBUTED}')
SP_ENABLE = ('is a memory up to 9 bits wide whose read is under an enable, like its write '
             '(`if (en) begin if (we) m[a] <= d; q <= m[a]; end`)',
             'A board built by the open-source tools reads wrong data from it. Instead, read it on '
             'every clock (`q <= m[a];` outside the `if`) and keep only the write under the enable '
             f'(to keep q the same, keep a the same), or {DISTRIBUTED}')


def pin(cell, name, constant, unconnected):
    """-> a 1-bit pin's value: '0' or '1' if tied to that constant, else the signal driving it.
    `unconnected` is what a pin the netlist leaves out counts as."""
    bits = cell['connections'].get(name, [unconnected])
    return constant.get(bits[0], bits[0])


def open_tool_faults(kind, cell, values, constant):
    """-> [the OPEN_TOOL_FAULTS entry for each fault this cell has]."""
    result = []
    # MULT9X9 and MULT18X18 with a sign input not tied to 0, unless both sign registers are on.
    # (Board check: a signed 9x9 and 18x18 multiply with the sign inputs on logic, with and
    # without the sign registers.)
    if kind in ('MULT9X9', 'MULT18X18'):
        signed = [pin(cell, sign, constant, '0') for sign in ('ASIGN', 'BSIGN')] != ['0', '0']
        sign_registers = values.get('ASIGN_REG', 0) == 1 and values.get('BSIGN_REG', 0) == 1
        if signed and not sign_registers:
            result.append(SIGNED_MULT)
    # SPX9 36 bits wide in WRITE_MODE 2 (read-first), only if it can write: a ROM built this way
    # (write enable WRE tied to 0) reads right on the board. (Board check: an SPX9, 36 bits,
    # WRITE_MODE 2.)
    if (kind == 'SPX9' and values.get('BIT_WIDTH', 36) == 36 and values.get('WRITE_MODE', 0) == 2
            and pin(cell, 'WRE', constant, '0') != '0'):
        result.append(READ_FIRST)
    # A single port up to 9 bits wide (SP, or SPX9 9 bits wide) whose clock enable CE isn't tied
    # to 1. yosys drives CE from logic for a memory whose whole always block is under an enable
    # (`if (!stall) begin if (we) m[a] <= d; q <= m[a]; end`). 10 to 36 bits wide the board gets
    # it right, and the two-port kinds are fine with one too. (Board check: an SP 4 bits wide
    # and an SPX9 9 bits wide, each with only CE on logic, in write modes 1 and 2.)
    narrow = kind == 'SP' or (kind == 'SPX9' and values.get('BIT_WIDTH', 36) == 9)
    if narrow and pin(cell, 'CE', constant, '1') != '1':
        result.append(SP_ENABLE)
    return result


def constants(module):
    """-> {bit: '0', '1', 'x' or 'z'} for the wires (bits) of a yosys netlist module that are
    tied to a constant: written as one, or driven by a GND or VCC cell."""
    result = {value: value for value in '01xz'}
    for cell in module['cells'].values():
        if cell['type'] in ('GND', 'VCC'):
            for bits in cell['connections'].values():
                result.update({bit: '0' if cell['type'] == 'GND' else '1' for bit in bits})
    return result


def settings(cell, constant):
    """-> {parameter: value} for a netlist cell: a number as an int (yosys writes it as binary
    digits), a word (like "SYNC") as itself. A block RAM's RESET_MODE is left out if every
    reset pin is tied to 0 (see RESET_PINS)."""
    result = {key: int(value, 2) if value and set(value) <= {'0', '1'} else value.strip()
              for key, value in cell['parameters'].items()}
    resets = [bit for pin in RESET_PINS for bit in cell['connections'].get(pin, [])]
    if all(constant.get(bit) == '0' for bit in resets):
        result.pop('RESET_MODE', None)
    return result


def differences(kind, config, values, cell, constant, defaults):
    """-> [(key, setting, fix)], one for each way a cell isn't set up as `config` says. key is
    the parameter or pin (or 'NARROW', or 'BIT_WIDTH' for two ports of the same width); setting
    is 'NAME=value' for a parameter, and for a pin 'NAME=value' if tied to another constant,
    'NAME driven by logic' if not tied, 'NAME not connected' if the netlist leaves it out; fix
    says what it should be (`set NAME to ...`, `tie NAME to ...`)."""
    result = []
    for key, allowed in config.items():
        if key == 'tied':
            continue
        value = values.get(key, defaults.get(key))
        if value not in allowed:
            narrow = key.startswith('BIT_WIDTH') and isinstance(value, int) and value < NARROWEST
            same = key in ('BIT_WIDTH_0', 'BIT_WIDTH_1') and (
                values.get('BIT_WIDTH_0', defaults.get('BIT_WIDTH_0'))
                == values.get('BIT_WIDTH_1', defaults.get('BIT_WIDTH_1')))
            result.append(('NARROW' if narrow else 'BIT_WIDTH' if same else key, f'{key}={value}',
                           f'set {key} to ' + ' or '.join(map(show, allowed))))
    # Both ports' widths wrong: one entry for the two.
    widths = [entry for entry in result if entry[1].startswith(('BIT_WIDTH_0=', 'BIT_WIDTH_1='))]
    if len(widths) == 2:
        result = ([entry for entry in result if entry not in widths]
                  + [(widths[0][0], f'{widths[0][1]}, {widths[1][1]}', widths[0][2])])
    for pin, value in config.get('tied', {}).items():
        bits = cell['connections'].get(pin)
        fix = f'tie {pin} to ' + (value[0] if len(set(value)) == 1 else f"{len(value)}'b{value}")
        if not bits:
            result.append((pin, f'{pin} not connected', fix))
        elif not all(bit in constant for bit in bits):
            result.append((pin, f'{pin} driven by logic', fix))
        elif ''.join(constant[bit] for bit in reversed(bits)) != value:
            result.append((pin, f'{pin}={"".join(constant[bit] for bit in reversed(bits))}', fix))
    return result


def show(value):
    """-> a parameter's value as you would write it in RTL: 0, "SYNC"."""
    return f'"{value}"' if isinstance(value, str) else str(value)


def reasons(found):
    """-> the message lines for a cell's differences() from its closest configuration: one for
    each setting a memory in RTL can have (RTL_MEANING, the cell's setting after it in brackets,
    for the course staff), and one for all the others together (BY_NAME)."""
    result = [f'{RTL_MEANING[key]} [{setting}]' for key, setting, _ in found if key in RTL_MEANING]
    by_name = [(setting, fix) for key, setting, fix in found if key not in RTL_MEANING]
    if by_name:
        result.append(BY_NAME.format(settings=', '.join(setting for setting, _ in by_name),
                                     fixes=', and '.join(fix for _, fix in by_name)))
    return result


def problems(module, fact):
    """-> [(cell type, cell, what's wrong)] for every cell in a yosys netlist module whose
    configuration isn't one CELLS lists for `fact` ('simulated' or 'timed'), every block RAM that
    never writes but holds data set up in a way never_written() refuses, every block RAM whose
    ports write in a way WRITE_PORTS refuses (either fact), and, if OPEN_TOOL_FAULTS is
    'refuse', every cell with an open-tool fault. A cell that fits no configuration gets what's
    wrong with it for the closest one (the first of those with the fewest differences). For
    'timed', a cell that the gate-level simulation refuses too gets what that says, so that both
    flows print the same lines for it."""
    constant = constants(module)
    result = []
    for name, cell in module['cells'].items():
        kind = cell['type']
        if kind == '$scopeinfo':  # yosys's notes on the design's hierarchy, not hardware
            continue
        values = settings(cell, constant)
        defaults = CELLS.get(kind, {}).get('defaults', {})
        why = misfit(kind, cell, values, constant, 'simulated')
        if not why:  # a read not run on both boards (NOT_ON_BOTH_BOARDS): the same in both flows
            why = (never_written(kind, cell, values, constant, defaults)
                   + words_read(kind, cell, values, constant, defaults)
                   + written_with_data(kind, cell, values, constant, defaults))
        if fact == 'timed' and not why:  # the logic cells fmax.py doesn't time (UNTIMED_LOGIC)
            why = misfit(kind, cell, values, constant, 'timed')
        why += how_it_writes(kind, cell, values, constant, defaults)
        why += port_a_controls(kind, cell, values, constant, defaults)
        why += output_enables(kind, cell, constant)
        if OPEN_TOOL_FAULTS == 'refuse':
            why += [f'{what}. {fix}' for what, fix in open_tool_faults(kind, cell, values, constant)]
        result += [(kind, name, text) for text in why]
    return result


def misfit(kind, cell, values, constant, fact):
    """-> [what's wrong] with a cell that fits none of the configurations CELLS lists for `fact`
    (none if it fits one)."""
    configs = CELLS.get(kind, {}).get(fact, NONE)
    if not configs:
        return [NO_KIND]
    defaults = CELLS[kind].get('defaults', {})
    found = [differences(kind, config, values, cell, constant, defaults) for config in configs]
    return reasons(min(found, key=len)) if all(found) else []


# The messages both flows print around their lines about cells: the gate-level build
# (`just test-programs-synth`, through main() below) and `just fmax` (scripts/fmax.py).
REFUSED = ("Your core uses the FPGA's block RAM or multipliers in a way the course's tools don't "
           'accept: a board gets it wrong, or the tools can\'t check it. Each line below names a '
           'memory or register in your core, and says what to change.')
REFUSED_END = "If you can't tell what to change, ask the course staff, and show them this message."
WARNED = ("Your core uses the FPGA's block RAM or multipliers in a way that simulates correctly, "
          'but that a board built with the open-source tools gets wrong. Each line below names a '
          'memory or register in your core, and says what to change.')


def report(found, prefix, inside=''):
    """-> the message for `found` ([(cell type, cell, what's wrong)]): one line for each type and
    problem, naming the registers or memories those cells are part of, every line starting with
    `prefix` ('error: ' or 'warning: '). `inside` is the path of the core in the netlist, left off
    the names, so that they are the names inside your core."""
    parts = defaultdict(set)
    for kind, cell, why in found:
        name = part_name(cell)
        parts[(kind, why)].add(name[len(inside):] if name.startswith(inside) else name)
    lines = [REFUSED if prefix == 'error: ' else WARNED]
    for (kind, why), names in sorted(parts.items()):
        names = ', '.join(sorted(names)[:4]) + (', ...' if len(names) > 4 else '')
        lines.append(f'  {names} ({cell_word(kind)}, {kind}): {why}' + ('' if why.endswith('.') else '.'))
    if prefix == 'error: ':
        lines.append(REFUSED_END)
    wrapped = [textwrap.fill(line, width=94, subsequent_indent='      ' if line.startswith('  ') else '',
                             break_long_words=False, break_on_hyphens=False)
               for line in lines]
    return '\n'.join(prefix + line for line in '\n'.join(wrapped).splitlines())


def warning_report(module, inside=''):
    """-> the warning for every cell with an open-tool fault in a yosys netlist module, or ''
    (always '' unless OPEN_TOOL_FAULTS is 'warn': with 'refuse', problems() has them)."""
    if OPEN_TOOL_FAULTS != 'warn':
        return ''
    constant = constants(module)
    found = [(cell['type'], name, f'{what}. {fix}') for name, cell in module['cells'].items()
             for what, fix in open_tool_faults(cell['type'], cell, settings(cell, constant), constant)]
    return report(found, 'warning: ', inside) if found else ''


def cell_word(kind):
    """-> what a kind of cell is, in a word or two."""
    if kind in WRITE_PORTS or kind.startswith('pROM'):
        return 'block RAM'
    if kind.startswith('MULT'):
        return 'multiplier'
    if kind in ('ALU54D', 'PADD9', 'PADD18'):
        return 'DSP block'
    return 'FPGA cell'


def part_name(cell):
    """A readable name for the register or memory a cell is part of: without yosys's suffixes
    and bit numbers (`dcache.data_mem.0.0` -> `dcache.data_mem`)."""
    text = cell.replace('\\', '')
    text = re.sub(r'_(DFF|DPX|SDP|SP|DP|LUT|MUX|ALU|MULT)\w*$', '', text)
    return re.sub(r'(\[\d+\]|\.\d+)+$', '', text)


def main():
    """gowin_cells.py [--warnings] <netlist.json>: print the warning, if any, then stop with the
    refusal, if any. With --warnings, only the warning (the gate-level recipes print it again at
    the end of their output, where it won't scroll away)."""
    netlist = json.load(open(sys.argv[-1], encoding='utf-8'))
    top = next(module for module in netlist['modules'].values()
               if int(module.get('attributes', {}).get('top', '0'), 2))
    warning = warning_report(top)
    if warning:
        print(warning)
    found = problems(top, 'simulated')
    if found and sys.argv[1] != '--warnings':
        # Every line starts with "error:", so a tool that keeps only error lines still shows
        # them all.
        sys.exit(report(found, 'error: '))


if __name__ == '__main__':
    main()
