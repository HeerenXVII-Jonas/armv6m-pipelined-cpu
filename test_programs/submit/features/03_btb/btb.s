@ Feature test: branch target buffer.
@ Once a B, BL or B<cond> has been taken twice in a row, its next taken
@ execution must cost no extra cycles (on MEM_PROFILE=none). This program
@ checks that every branch does the right thing; the cycles are checked from
@ the trace with
@   MEM_PROFILE=none just test-program submit/features/03_btb
@   tools/branch_report.py submit/features/03_btb --check btb
@
@ What it runs:
@   1. one loop, 40 times round, with a B forward, a BL to a function (and
@      its return), a B<cond> forward that is always taken, a straddling BL,
@      and the loop's own backward B<cond>: each is taken every time
@   2. a B<cond> that is taken 12 times, then not taken 12 times, then
@      taken again: the buffer's guess goes stale and must be undone
@   3. a B<cond> taken every other time (the buffer alone guesses wrong
@      half the time; the result must still be right)
@   4. a chain of B to B to B, so a predicted target is itself a branch
@ After every unconditional branch there is a `b fail`, which must never
@ reach execute.
@ Pass: 0x600D600D at 0x20000000. On a failure, 0xBAD0BAD0 there and the
@ number of the failed check at 0x20000004.

    .syntax unified
    .cpu cortex-m0
    .thumb
    .text

    ldr  r4, =0x20000000
    movs r0, #0
    str  r0, [r4]
    str  r0, [r4, #4]
    movs r7, #0                 @ check number

@ ---- 1. a loop of always-taken branches ----
    movs r6, #0
    movs r5, #40
    .balign 4
1:
    b    11f                    @ B forward
    b    fail
11: bl   func_a                 @ BL (offset 2: straddles two words)
    cmp  r6, #0
    bne  12f                    @ B<cond> forward, always taken
    b    fail
    nop
12: adds r6, #1
    bl   func_b                 @ BL
    subs r5, #1
    bne  1b                     @ backward B<cond>
    adds r7, #1                 @ check 1: 40 * (1 + 1 + 2) = 160
    cmp  r6, #160
    beq  1f
    b    fail
1:

@ ---- 2. taken 12 times, not taken 12, taken 12 ----
    movs r6, #0                 @ times taken
    movs r2, #0                 @ times not taken
    movs r1, #0                 @ i
2:  cmp  r1, #12
    bcc  21f
    cmp  r1, #24
    bcs  21f
    adds r2, #1                 @ 12 <= i < 24: not taken
    b    22f
    b    fail
21: adds r6, #1                 @ the B<cond>s above are the ones under test
22: adds r1, #1
    cmp  r1, #36
    bne  2b
    adds r7, #1                 @ check 2
    cmp  r6, #24
    bne  fail_far2
    cmp  r2, #12
    beq  2f
fail_far2:
    b    fail
2:

@ ---- 3. taken every other time ----
    movs r6, #0
    movs r2, #0
    movs r1, #32
    movs r3, #1
3:  tst  r1, r3
    beq  31f                    @ taken when r1 is even
    adds r2, #1
31: adds r6, #1
    subs r1, #1
    bne  3b
    adds r7, #1                 @ check 3: 16 odd values of r1 in 32..1
    cmp  r2, #16
    bne  fail_far3
    cmp  r6, #32
    beq  3f
fail_far3:
    b    fail
3:

@ ---- 4. B to B to B ----
    movs r6, #0
    movs r5, #20
4:  b    41f
    b    fail
41: b    42f
    b    fail
42: b    43f
    b    fail
43: adds r6, #1
    subs r5, #1
    bne  4b
    adds r7, #1                 @ check 4
    cmp  r6, #20
    beq  4f
    b    fail
4:

    ldr  r0, =0x600D600D
    str  r0, [r4]
    udf  #0

@ ---- functions ----
    .balign 4
func_a:
    adds r6, #1
    bx   lr
    b    fail

    .balign 4
    nop
func_b:
    adds r6, #2
    bx   lr
    b    fail

fail:
    ldr  r4, =0x20000000
    str  r7, [r4, #4]
    ldr  r0, =0xBAD0BAD0
    str  r0, [r4]
    udf  #0

    .global HardFault_Handler
    .thumb_func
HardFault_Handler:
    ldr  r4, =0x20000000
    ldr  r0, =0xBAD0BAD0
    str  r0, [r4]
    udf  #0

    .ltorg
