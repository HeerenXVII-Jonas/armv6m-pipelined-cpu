@ Feature test: early branches.
@ A taken B or BL, or a taken backward B<cond>, must cost at most one extra
@ cycle (on MEM_PROFILE=none), unless the instruction just before the
@ B<cond> sets the flags. This program checks that every branch does the
@ right thing; the cycles are checked from the trace with
@   MEM_PROFILE=none just test-program submit/features/02_earlyBranches
@   tools/branch_report.py submit/features/02_earlyBranches --check early-branches
@
@ What it runs (each part loops, so most executions are warm in the
@ instruction cache):
@   1. backward B<cond> taken, flags set two instructions before
@   2. backward B<cond> with the flags set just before (exempt from the
@      cycle rule, but must be right)
@   3. B forward and backward, the branch and its target at each halfword
@      of a word, and a B whose target is another B
@   4. BL to a word-aligned and a halfword-aligned function, and a BL that
@      straddles two words
@   5. a backward B<cond> that is never taken (a static "backward = taken"
@      guess is wrong every time: the wrong path must not run)
@   6. a backward B<cond> right after a load, whose flags come from that load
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

@ ---- 1. backward B<cond>, flags set two instructions before ----
    movs r6, #0
    movs r1, #20
1:  adds r6, #1
    subs r1, #1
    nop                         @ (doesn't set the flags)
    bne  1b
    adds r7, #1                 @ check 1
    cmp  r6, #20
    beq  1f
    b    fail
1:

@ ---- 2. backward B<cond>, flags set just before ----
    movs r1, #0
2:  adds r1, #1
    cmp  r1, #15
    bcc  2b
    adds r7, #1                 @ check 2
    cmp  r1, #15
    beq  2f
    b    fail
2:

@ ---- 3. B at both halfwords, targets at both halfwords, B to B ----
    movs r6, #0
    movs r5, #12
    .balign 4
3:
    b    b3_t1                  @ B at offset 0 -> target at offset 2
    b    fail
    .balign 4
    nop
b3_t1:
    adds r6, #1
    nop
    b    b3_t2                  @ B at offset 2 -> target at offset 0
    b    fail
    .balign 4
b3_t2:
    adds r6, #1
    b    b3_t3                  @ B to B
    b    fail
b3_t3:
    b    b3_t4
    b    fail
b3_t4:
    adds r6, #1
    subs r5, #1
    beq  b3_done
    b    3b                     @ B backward
    b    fail
b3_done:
    adds r7, #1                 @ check 3
    cmp  r6, #36
    beq  3f
    b    fail
3:

@ ---- 4. BL: aligned function, halfword-aligned function, straddling BL ----
    movs r6, #0
    movs r5, #10
    .balign 4
4:
    bl   func_word              @ BL at offset 0
    adds r6, #1
    bl   func_half              @ BL at offset 2: straddles two words
    adds r6, #1
    nop
    bl   func_word
    subs r5, #1
    bne  4b
    adds r7, #1                 @ check 4: 10 * (1+1+2+1+1) = 60
    cmp  r6, #60
    beq  4f
    b    fail
4:

@ ---- 5. backward B<cond> never taken ----
    movs r2, #0
    movs r1, #10
5:  adds r2, #1                 @ runs once, unless the beq below is taken
51: cmp  r1, #100
    beq  5b                     @ never taken: r1 is never 100
    subs r1, #1
    bne  51b
    adds r7, #1                 @ check 5
    cmp  r2, #1
    beq  5f
    b    fail
5:

@ ---- 6. backward B<cond> on a just-loaded value ----
    ldr  r3, =0x20000100
    movs r0, #5
    str  r0, [r3]
    movs r6, #0
6:  adds r6, #1
    ldr  r0, [r3]
    subs r0, #1
    str  r0, [r3]
    ldr  r1, [r3]
    cmp  r1, #0
    bne  6b
    adds r7, #1                 @ check 6
    cmp  r6, #5
    beq  6f
    b    fail
6:

    ldr  r0, =0x600D600D
    str  r0, [r4]
    udf  #0

@ ---- functions ----
    .balign 4
func_word:
    adds r6, #1
    bx   lr
    b    fail

    .balign 4
    nop
func_half:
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
