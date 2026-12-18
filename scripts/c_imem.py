"""Write a program's .imem from its linked image (`just compile` and `just assemble` run this).

Usage: c_imem.py <program.c or .s> <image.bin> <disassembly> <out.imem>

<image.bin> is the linked program as objcopy -O binary writes it: every byte
of Code, from address 0, including the initial values of the initialized
globals at the end (startup.s copies them to SRAM). <disassembly> is
`objdump -d -z` of the same program, which gives each instruction's text for
the .imem's comments.

The .imem's header is the source's leading comment lines (`//` in C, `@` in
assembly), then `@00000000`, then one instruction per line (its bytes, low byte
first, and its disassembly in a comment), with labels as comment lines. The
bytes after the last instruction (the globals' initial values) follow, a word
per line.
"""

import re
import sys
from pathlib import Path


def main():
    source, image, disassembly, out = map(Path, sys.argv[1:])
    code = image.read_bytes()

    lines = []
    marker = '@' if source.suffix == '.s' else '//'
    for line in source.read_text().splitlines():
        if not line.startswith(marker):
            break
        text = re.sub(r'^(//|@) ?', '', line)
        lines.append('// ' + text if text else '//')
    lines += ['', '@00000000']

    # objdump lines: `<address> <label>:` and `   <address>:\t<halfwords>\t<mnemonic>\t<operands>`.
    end = 0
    for line in disassembly.read_text().splitlines():
        label = re.fullmatch(r'[0-9a-f]+ <([^.$][^>+-]*)>:', line)
        if label:
            lines.append(f'// {label[1]}:')
            continue
        inst = re.fullmatch(r' *([0-9a-f]+):\t([0-9a-f ]+?) *\t([^\t]*)(?:\t(.*))?', line)
        if not inst:
            continue
        address = int(inst[1], 16)
        size = sum(len(h) // 2 for h in inst[2].split())
        if address != end:
            sys.exit(f'error: {out}: the disassembly skips from {end:#x} to {address:#x}')
        data = code[address:address + size]
        # objdump prints each halfword (or word) as one number; the image is little endian.
        printed = b''.join(int(h, 16).to_bytes(len(h) // 2, 'little') for h in inst[2].split())
        if data != printed:
            sys.exit(f'error: {out}: the disassembly at {address:#x} doesn\'t match the image')
        operands = (inst[4] or '').split('\t')[0]  # without objdump's own comment
        text = f'{inst[3]:<5} {operands}'.rstrip()
        lines.append(f'{" ".join(f"{b:02X}" for b in data):<11}  // {text}')
        end = address + size

    if end < len(code):
        lines.append('// The initial values of the initialized globals (.data), which')
        lines.append('// startup.s copies to SRAM:')
        for address in range(end, len(code), 4):
            word = code[address:address + 4]
            lines.append(f'{" ".join(f"{b:02X}" for b in word):<11}  // '
                         f'.word 0x{int.from_bytes(word, "little"):0{2 * len(word)}x}')

    out.write_text('\n'.join(lines) + '\n')


if __name__ == '__main__':
    main()
