@ MULS (T1, A6.7.44): the low 32 bits of the product, N and Z from the result,
@ C and V left as they were. Checks products (overflow, signs, zero, Rd = Rn),
@ the flags, and forwarding: a load straight into a MUL, a MUL result used,
@ stored or multiplied again the next instruction, and a MUL loop.
@ Self-checking: stores 0x600D600D at 0x20000000 on success, 1 on failure.
@ No cycle assumptions.
    .syntax unified
    .cpu cortex-m0
    .thumb
    .text

    .macro MULCHK a, b, exp
    ldr  r0, =\a
    ldr  r1, =\b
    muls r0, r1, r0
    ldr  r2, =\exp
    cmp  r0, r2
    beq  1f
    b    fail                   @ fail is out of a conditional branch's reach
1:
    .endm

    ldr  r4, =0x20000000
    movs r0, #0
    str  r0, [r4]

    @ products
    MULCHK 0x00000007, 0x00000006, 0x0000002a
    MULCHK 0x12345678, 0x9abcdef0, 0x242d2080   @ only the low 32 bits
    MULCHK 0xffffffff, 0xffffffff, 0x00000001   @ -1 * -1
    MULCHK 0x00010000, 0x00010000, 0x00000000   @ 2^32 wraps to 0
    MULCHK 0x80000000, 0x00000002, 0x00000000
    MULCHK 0xfffffff1, 0x00000003, 0xffffffd3   @ -15 * 3 = -45
    MULCHK 0x7fffffff, 0x7fffffff, 0x00000001
    MULCHK 0xdeadbeef, 0x00000000, 0x00000000
    MULCHK 0x0000ffff, 0x0000ffff, 0xfffe0001
    MULCHK 0x89abcdef, 0x00000001, 0x89abcdef
    MULCHK 0x55555555, 0x00000003, 0xffffffff

    @ other registers, and the result register also the first operand
    ldr  r6, =0x00001234
    ldr  r7, =0x00005678
    muls r7, r6, r7
    ldr  r2, =0x06260060
    cmp  r7, r2
    bne  fail

    @ flags 1: zero result sets Z, clears N; C=1 and V=0 kept
    ldr  r0, =0x00010000
    ldr  r1, =0x00010000
    cmp  r0, r0                 @ N=0 Z=1 C=1 V=0
    muls r0, r1, r0             @ 0
    bne  fail
    bmi  fail
    bcc  fail
    bvs  fail

    @ flags 2: positive result clears Z and N; C=0 and V=1 kept
    ldr  r2, =0x7fffffff
    ldr  r0, =7
    ldr  r1, =6
    adds r3, r2, #1             @ N=1 Z=0 C=0 V=1
    muls r0, r1, r0             @ 42
    beq  fail
    bmi  fail
    bcs  fail
    bvc  fail
    cmp  r0, #42
    bne  fail

    @ flags 3: negative result sets N; C=1 and V=1 kept
    ldr  r2, =0x80000000
    ldr  r0, =0xfffffff1
    ldr  r1, =3
    adds r3, r2, r2             @ N=0 Z=1 C=1 V=1
    muls r0, r1, r0             @ -45
    bpl  fail
    beq  fail
    bcc  fail
    bvc  fail

    @ flags 4: MUL right before a conditional branch on its own result
    movs r0, #0
    movs r1, #5
    muls r0, r1, r0
    bne  fail                   @ must see Z=1 from the MUL

    @ forwarding: a load straight into a MUL (load-use)
    ldr  r0, =0x00000101
    str  r0, [r4, #8]
    movs r0, #0x11
    ldr  r1, [r4, #8]
    muls r0, r1, r0             @ 0x11 * 0x101 = 0x1111
    ldr  r2, =0x00001111
    cmp  r0, r2
    bne  fail

    @ forwarding: both operands loaded back to back
    ldr  r0, =0x00010001
    str  r0, [r4, #12]
    ldr  r0, [r4, #8]
    ldr  r1, [r4, #12]
    muls r0, r1, r0             @ 0x101 * 0x10001 = 0x01010101
    ldr  r2, =0x01010101
    cmp  r0, r2
    bne  fail

    @ forwarding: MUL result used by the very next instruction
    movs r0, #9
    movs r1, #7
    muls r0, r1, r0
    adds r2, r0, #1             @ 64
    cmp  r2, #64
    bne  fail

    @ forwarding: MUL result stored straight away
    movs r0, #13
    movs r1, #11
    muls r0, r1, r0
    str  r0, [r4, #16]
    ldr  r3, [r4, #16]
    cmp  r3, #143
    bne  fail

    @ chain: a square of a square... (3^16), each MUL using the last one
    movs r0, #3
    muls r0, r0, r0
    muls r0, r0, r0
    muls r0, r0, r0
    muls r0, r0, r0
    ldr  r2, =0x0290d741
    cmp  r0, r2
    bne  fail

    @ three factors, back to back
    ldr  r0, =0x1234
    ldr  r1, =0x5678
    ldr  r2, =0x9abc
    muls r0, r1, r0
    muls r0, r2, r0
    ldr  r3, =0x60220680
    cmp  r0, r3
    bne  fail

    @ a loop: 10! = 3628800
    movs r0, #1
    movs r1, #10
fact:
    muls r0, r1, r0
    subs r1, #1
    bne  fact
    ldr  r2, =3628800
    cmp  r0, r2
    bne  fail

    ldr  r0, =0x600d600d
    str  r0, [r4]
    udf  #0
fail:
    movs r0, #1
    str  r0, [r4]
    udf  #0
    .ltorg
