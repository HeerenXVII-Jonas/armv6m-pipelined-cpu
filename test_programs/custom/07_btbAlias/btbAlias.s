@ The branch target buffer's tags are only pc[10:1], so code 2 KiB apart
@ shares entries: fetch can predict a jump for an instruction that isn't
@ the branch the entry was made for. Decode (and execute) must undo every
@ such wrong guess. This runs, 6 times round, a function alias_a and, 2 KiB
@ further on, alias_b, laid out so that:
@   alias_a+0  B (taken): its entry also hits alias_b+0, an ADDS
@   alias_a+8  BEQ (taken, flags set just before): its entry also hits
@              alias_b+8, a BNE (taken, flags set just before) with another
@              target; the two keep overwriting the entry's target
@ r6 counts the instructions that must run: 6 * (1 + 3) = 24.
@ Pass: 0x600D600D at 0x20000000. A wrong path stores 0xBAD0BAD0 there.
@ Co-authored by Claude.
    .syntax unified
    .cpu cortex-m0
    .thumb
    .text

    ldr  r4, =0x20000000
    movs r0, #0
    str  r0, [r4]
    movs r6, #0
    movs r5, #6
1:  bl   alias_a
    bl   alias_b
    subs r5, #1
    bne  1b
    cmp  r6, #24
    bne  fail
    ldr  r0, =0x600D600D
    str  r0, [r4]
    udf  #0

fail:
    ldr  r4, =0x20000000
    ldr  r0, =0xBAD0BAD0
    str  r0, [r4]
    udf  #0

    .global HardFault_Handler
    .thumb_func
HardFault_Handler:
    b    fail

    .ltorg

    .balign 4
alias_a:
    b    11f                    @ +0
    b    fail                   @ +2
11: movs r0, #0                 @ +4
    cmp  r0, #0                 @ +6
    beq  12f                    @ +8
    b    fail                   @ +10
12: adds r6, #1                 @ +12
    bx   lr                     @ +14

    .org alias_a + 0x800
alias_b:
    adds r6, #1                 @ +0: not a branch
    nop                         @ +2
    movs r0, #1                 @ +4
    cmp  r0, #0                 @ +6
    bne  21f                    @ +8: taken, to +14
    udf  #0                     @ +10 (halts with no pass word: b fail can't reach)
    udf  #0                     @ +12
21: adds r6, #2                 @ +14
    bx   lr                     @ +16
