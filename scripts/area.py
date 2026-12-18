#!/usr/bin/env python3
"""Print your core's FPGA area.

    area.py <synthesis stat file>

Builds on different machines have occasionally differed (Mac and Linux, say).
"""

import fnmatch
import json
import sys

# DSP blocks (multipliers and their adders)
DSP_CELLS = ("MULT*", "ALU54*", "PADD*")
# RAM: LUT RAM (RAM16*) and block RAM
RAM_CELLS = ("RAM16*", "SDP*", "SP*", "DP*", "pROM*")


def fpga_area(stat_text):
    """The area from the text of a stat file: LUT1-LUT4, ALU, and every DFF* cell ("total",
    and those cells, "cells"), plus the DSP and RAM cells used ("dsp", "ram", not in the total)
    and every cell ("all_cells"). None if the text isn't a stat file (e.g. synthesis didn't
    finish)."""
    try:
        cells = json.loads(stat_text)["design"]["num_cells_by_type"]
    except (TypeError, ValueError, KeyError):
        return None
    counted = {k: v for k, v in cells.items()
               if isinstance(v, int) and (k in ("LUT1", "LUT2", "LUT3", "LUT4", "ALU")
                                          or fnmatch.fnmatchcase(k, "DFF*"))}
    def matching(patterns):
        return {k: v for k, v in sorted(cells.items())
                if isinstance(v, int) and v and any(fnmatch.fnmatchcase(k, p) for p in patterns)}
    every = {k: v for k, v in sorted(cells.items()) if isinstance(v, int)}
    return {"total": sum(counted.values()), "cells": counted, "dsp": matching(DSP_CELLS),
            "ram": matching(RAM_CELLS), "all_cells": every}


def special_resources_text(area):
    """The special resources a core uses, e.g. "16 RAM16SDP4 (LUT RAM), 1 MULT36X36 (DSP)";
    "" for none."""
    def kind(cell):
        if any(fnmatch.fnmatchcase(cell, p) for p in DSP_CELLS):
            return "DSP"
        return "LUT RAM" if cell.startswith("RAM16") else "block RAM"
    cells = {**(area.get("dsp") or {}), **(area.get("ram") or {})}
    return ", ".join(f"{n} {cell} ({kind(cell)})" for cell, n in cells.items())


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.split("\n\n")[1])
    try:
        with open(sys.argv[1]) as f:
            area = fpga_area(f.read())
    except OSError as e:
        sys.exit(f"Can't read the stat file: {e}")
    if area is None:
        sys.exit(f"{sys.argv[1]} isn't a synthesis stat file")
    print(f"FPGA area: {area['total']}")
    print("  " + ", ".join(f"{n} {cell}" for cell, n in sorted(area["cells"].items()) if n))
    print("FPGA special resources used (free: not in the area): "
          + (special_resources_text(area) or "none"))


if __name__ == "__main__":
    main()
