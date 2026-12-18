#!/usr/bin/env python3
"""Library directories of the FPGA's cells, for the tools.

    gowin_lib.py <models dir> <stubs dir>
    gowin_lib.py --check     (do the stubs' parameters and ports still match yosys's cells?)

A library directory has one file per module (`MULT18X18.v`): a tool opens a module's file
only when nothing else defines the module. So a module of your own that happens to have a cell's
name (say, `SP` for a stack pointer) still wins, and a design that uses no cell never reads them.

This script writes two such directories, from scripts/gowin_dsp_sim.v and gowin_bram_sim.v:
- <models dir>: each module of the two files whole, for RTL simulation and `just lint`. It also
  holds lint_off.vlt, a Verilator settings file that turns off the warnings in these files:
  they would be about our models, not your code. (`just lint` passes it.) The one warning a
  settings file can't turn off, TIMESCALEMOD, is turned off by a comment in each file.
- <stubs dir>: for synthesis (`just synthesize`, `just fmax`), each cell as an empty
  `(* blackbox *)` module, with only its ports and parameters. Synthesis keeps a blackbox as the
  cell itself, with its parameters, instead of building it from the model's logic.

The justfile runs it before the recipes that need it. Which cell setups the gate-level
simulation and `just fmax` take is up to scripts/gowin_cells.py.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MODEL_FILES = [os.path.join(HERE, 'gowin_dsp_sim.v'), os.path.join(HERE, 'gowin_bram_sim.v')]
# The statements a stub keeps: the module line, the ports' directions and widths, and the
# parameters (not the localparams, which are the model's own: synthesis would keep them as
# cell parameters, and then stop because the FPGA's cell has no such parameter).
STUB_KEEPS = ('module', 'input', 'output', 'parameter')
# Parameters that only our models have, which a stub leaves out for the same reason: ALU54D's
# ALUMODE (the model stops if it's given, so that it isn't mistaken for ALUD_MODE).
MODEL_ONLY = {'ALUMODE'}


def modules(path):
    """-> [(name, text)] for each module in a Verilog file, in order."""
    text = open(path, encoding='utf-8').read()
    return [(m.group(1), m.group(0))
            for m in re.finditer(r'^module\s+(\w+).*?^endmodule\b.*?$', text, re.S | re.M)]


def stub(text):
    """A module's text -> its blackbox stub."""
    code = re.sub(r'/\*.*?\*/', '', text, flags=re.S)       # drop comments
    code = re.sub(r'//[^\n]*', '', code)
    statements = [' '.join(s.split()) for s in code.split(';')]
    kept = [s + ';' for s in statements if s.split(' ', 1)[0] in STUB_KEEPS
            and not (s.startswith('parameter') and s.split()[1] in MODEL_ONLY)]
    return '(* blackbox *)\n' + '\n'.join(kept) + '\nendmodule\n'


def is_cell(text):
    """Is a module one of the FPGA's cells, not a helper module the models share? (The cells
    list their ports by name only, `module SP (DO, DI, ...);`; the helpers declare them in the
    header, `module gowin_dsp_reg #(...) (input ...);`.)"""
    return not re.match(r'module\s+\w+\s*#', text) and not re.search(r'\(\s*(input|output)\b',
                                                                       text.split(';', 1)[0])


def write(path, text):
    """Write a file, unless it already holds `text`. (Several recipes can run this at once, so
    a file is never left half-written: it is written under another name, then renamed.)"""
    if os.path.exists(path) and open(path, encoding='utf-8').read() == text:
        return
    temporary = f'{path}.{os.getpid()}'
    with open(temporary, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(temporary, path)


def write_library(models, stubs):
    """Write the two directories (models None: only the stubs; fmax.py does that)."""
    for directory in (models, stubs):
        if directory:
            os.makedirs(directory, exist_ok=True)
    if models:
        write(os.path.join(models, 'lint_off.vlt'),
              '`verilator_config\n// No warnings from the FPGA cell models (scripts/gowin_lib.py)\n'
              'lint_off -file "*/gowin-lib/models/*"\n')
    for path in MODEL_FILES:
        source = os.path.basename(path)
        for name, text in modules(path):
            origin = f'from scripts/{source} (written by scripts/gowin_lib.py)'
            if models:
                write(os.path.join(models, name + '.v'),
                      f'// {name}, {origin}\n/* verilator lint_off TIMESCALEMOD */\n{text}\n')
            if is_cell(text):
                write(os.path.join(stubs, name + '.v'), f'// {name}: a stub for synthesis, {origin}\n'
                      + stub(text))


def ports(text):
    """-> {port name: (direction, width)} from a module's text (its `input [35:0] DI, ...;`
    statements)."""
    code = re.sub(r'//[^\n]*', '', re.sub(r'/\*.*?\*/', '', text, flags=re.S))
    result = {}
    for direction, msb, lsb, names in re.findall(
            r'\b(input|output|inout)\b\s*(?:wire|reg)?\s*(?:\[\s*(\d+)\s*:\s*(\d+)\s*\])?([^;]*);', code):
        width = abs(int(msb) - int(lsb)) + 1 if msb else 1
        for name in re.findall(r'\w+', names):
            result[name] = (direction, width)
    return result


def check():
    """-> [what differs]: each stub's parameters, and its ports (direction and width), against
    yosys's own definition of the cell (gowin/cells_xtra_gw2a.v, or cells_sim.v for SP and
    SPX9). Synthesis writes every parameter a stub has into the netlist, and stops on one the
    FPGA's cell doesn't have; a port of the wrong width would be cut or padded."""
    import subprocess
    share = subprocess.run(['yosys-config', '--datdir'], capture_output=True, text=True,
                           check=True).stdout.strip()
    theirs_text = ''.join(open(os.path.join(share, 'gowin', f), encoding='utf-8').read()
                          for f in ('cells_xtra_gw2a.v', 'cells_sim.v'))
    names = lambda text: set(re.findall(r'(\w+)\s*=', ' '.join(re.findall(r'parameter ([^;]*);', text))))
    problems = []
    for path in MODEL_FILES:
        for name, text in modules(path):
            if not is_cell(text):
                continue
            theirs = re.search(r'^module %s\b.*?^endmodule' % name, theirs_text, re.S | re.M)
            if not theirs:
                problems.append(f'{name}: yosys has no such cell')
                continue
            mine, yosys = names(stub(text)), names(theirs.group(0))
            if mine != yosys:
                problems.append(f'{name}: only the stub has {sorted(mine - yosys)}, '
                                f'only yosys has {sorted(yosys - mine)}')
            mine, yosys = ports(stub(text)), ports(theirs.group(0))
            if mine != yosys:
                differ = sorted(p for p in set(mine) | set(yosys) if mine.get(p) != yosys.get(p))
                problems.append(f'{name}: ports differ: ' + ', '.join(
                    f'{p} (stub {mine.get(p)}, yosys {yosys.get(p)})' for p in differ))
    return problems


if __name__ == '__main__':
    if sys.argv[1:] == ['--check']:  # do the stubs still match yosys's cells?
        found = check()
        print('\n'.join(found) or 'gowin_lib.py: every stub matches yosys\'s cell')
        sys.exit(1 if found else 0)
    write_library(sys.argv[1], sys.argv[2])
