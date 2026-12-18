@ Hints and barriers: YIELD, WFE, WFI, SEV (T1) and DMB, DSB (T1), with NOP
@ and ISB. On this core each may do nothing (ARMv6-M A6.7.21/22/57/75/76/77),
@ so check that they don't fault, change registers or flags, break forwarding,
@ branches, loads and stores around them, or hang: WFI with PRIMASK set, a
@ WFI loop woken by IRQ0 (see hints.irqs), and hints in exception handlers.
@ Self-checking: stores 0x600D600D at 0x20000000 on success, 1 on failure
@ (an undefined hint would HardFault into Default_Handler and halt).
    .syntax unified
    .cpu cortex-m0
    .thumb
    .text

    ldr  r4, =0x20000000
    movs r0, #0
    str  r0, [r4]
    str  r0, [r4, #4]           @ IRQ0 flag
    str  r0, [r4, #8]           @ SVC count

    @ 1. registers and flags survive every hint and barrier
    ldr  r0, =0xb0000000        @ N=1 Z=0 C=1 V=1
    msr  APSR_nzcvq, r0
    ldr  r0, =0x11111111
    ldr  r1, =0x22222222
    ldr  r2, =0x33333333
    ldr  r3, =0x44444444
    ldr  r5, =0x55555555
    ldr  r6, =0x66666666
    ldr  r7, =0x77777777
    .inst.n 0xbf00              @ NOP T1 (plain `nop` assembles to mov r8, r8 here)
    yield
    wfe
    wfi
    sev
    dmb  sy
    dsb  sy
    isb  sy
    wfi
    wfi
    dsb  sy
    dmb  sy
    yield
    sev
    wfe
    bpl  fail
    beq  fail
    bcc  fail
    bvc  fail
    mov  r8, r4                 @ r4 is the scratch register for the checks
    ldr  r4, =0x11111111
    cmp  r0, r4
    bne  fail
    ldr  r4, =0x22222222
    cmp  r1, r4
    bne  fail
    ldr  r4, =0x33333333
    cmp  r2, r4
    bne  fail
    ldr  r4, =0x44444444
    cmp  r3, r4
    bne  fail
    ldr  r4, =0x55555555
    cmp  r5, r4
    bne  fail
    ldr  r4, =0x66666666
    cmp  r6, r4
    bne  fail
    ldr  r4, =0x77777777
    cmp  r7, r4
    bne  fail
    mov  r4, r8
    @ and the flags read back as they were set (cmp above changed them since,
    @ so set them again and read them straight after the hints)
    ldr  r0, =0x50000000        @ N=0 Z=1 C=0 V=1
    msr  APSR_nzcvq, r0
    wfi
    dsb  sy
    yield
    mrs  r1, APSR
    cmp  r0, r1
    bne  fail

    @ 2. forwarding across a hint, and a load right before one
    movs r0, #5
    yield
    adds r1, r0, #1             @ 6
    sev
    adds r1, r1, #1             @ 7
    cmp  r1, #7
    bne  fail
    str  r1, [r4, #12]
    ldr  r2, [r4, #12]
    wfi
    adds r2, r2, #1             @ 8
    cmp  r2, #8
    bne  fail

    @ 3. stores and loads across the barriers
    ldr  r0, =0xcafef00d
    str  r0, [r4, #16]
    dmb  sy
    ldr  r1, [r4, #16]
    cmp  r0, r1
    bne  fail
    ldr  r0, =0x0badf00d
    str  r0, [r4, #20]
    dsb  sy
    ldr  r1, [r4, #20]
    cmp  r0, r1
    bne  fail
    movs r0, #0xa5
    strb r0, [r4, #24]
    dsb  sy
    dmb  sy
    ldrb r1, [r4, #24]
    cmp  r1, #0xa5
    bne  fail
    @ a peripheral: SysTick's reload value (SysTick stays off)
    ldr  r3, =0xe000e014
    ldr  r0, =0x00012345
    str  r0, [r3]
    dsb  sy
    ldr  r1, [r3]
    cmp  r0, r1
    bne  fail

    @ 4. hints in a loop, between the flags' setter and the branch on them
    movs r0, #0
    movs r1, #6
loop:
    wfe
    adds r0, #2
    sev
    subs r1, #1
    yield
    bne  loop
    cmp  r0, #12
    bne  fail

    @ 5. hints around branches and calls
    movs r0, #0
    b    over
    wfi                         @ skipped
    movs r0, #99                @ skipped
over:
    dsb  sy
    cmp  r0, #0
    bne  fail
    movs r0, #3
    bl   hinted_call
    cmp  r0, #4
    bne  fail

    @ 6. WFI and WFE with interrupts masked must not hang
    cpsid i
    wfi
    wfe
    cpsie i

    @ 7. hints inside the SVC handler
    svc  #1
    ldr  r0, [r4, #8]
    cmp  r0, #1
    bne  fail

    @ 8. the usual idle loop: WFI until IRQ0's handler sets the flag
irq_arm:
    .inst.n 0xbf00              @ NOP T1; hints.irqs raises IRQ0 a while after this
wait:
    wfi
    ldr  r0, [r4, #4]
    cmp  r0, #0
    beq  wait
    cmp  r0, #1
    bne  fail

    ldr  r0, =0x600d600d
    str  r0, [r4]
    udf  #0
fail:
    movs r0, #1
    str  r0, [r4]
    udf  #0

    .thumb_func
hinted_call:
    wfi
    adds r0, #1
    isb  sy
    bx   lr

    .global SVC_Handler
    .thumb_func
SVC_Handler:
    wfi
    dsb  sy
    ldr  r1, =0x20000008
    ldr  r0, [r1]
    yield
    adds r0, #1
    dmb  sy
    str  r0, [r1]
    sev
    bx   lr

    .global IRQ0_Handler
    .thumb_func
IRQ0_Handler:
    ldr  r1, =0x20000004
    movs r0, #1
    str  r0, [r1]
    dsb  sy
    bx   lr
    .ltorg
