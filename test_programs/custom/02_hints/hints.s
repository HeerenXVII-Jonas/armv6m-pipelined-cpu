@ The four hints YIELD, WFE, WFI and SEV must run as NOPs: no HardFault, the
@ PC moves on by 2, and registers and flags are untouched. No interrupt is
@ pending, so a WFI or WFE that really waits hangs this program.
@ Each hint is followed by an adds r5, #1 (skipped if the hint is taken as
@ 4 bytes); r5 must end at 8. Pass: 0x600D600D at 0x20000000. A HardFault
@ stores 0xBAD0BAD0 there instead. No cycle assumptions.
@ Co-authored by Claude.
.syntax unified
.cpu cortex-m0
.thumb
.text
    ldr r4, =0x20000000
    movs r0, #0
    str r0, [r4]
    movs r5, #0

    @ round 1: Z=1 C=1 N=0 across each hint, r0-r3 hold known values
    movs r0, #0x11
    movs r1, #0x22
    movs r2, #0x33
    movs r3, #0x44
    cmp r0, r0
    .inst.n 0xbf10          @ YIELD
    adds r5, #1
    cmp r0, r0
    .inst.n 0xbf20          @ WFE
    bne fail
    bcc fail
    adds r5, #1
    cmp r0, r0
    .inst.n 0xbf30          @ WFI
    bne fail
    bcc fail
    adds r5, #1
    cmp r0, r0
    .inst.n 0xbf40          @ SEV
    bne fail
    bcc fail
    adds r5, #1

    @ round 2: N=1 Z=0 C=0 across each hint (0 - 1)
    movs r6, #0
    subs r7, r6, #1
    .inst.n 0xbf10          @ YIELD
    bpl fail
    bcs fail
    beq fail
    adds r5, #1
    subs r7, r6, #1
    .inst.n 0xbf20          @ WFE
    bpl fail
    bcs fail
    adds r5, #1
    subs r7, r6, #1
    .inst.n 0xbf30          @ WFI
    bpl fail
    bcs fail
    adds r5, #1
    subs r7, r6, #1
    .inst.n 0xbf40          @ SEV
    bpl fail
    bcs fail
    adds r5, #1

    @ back to back, then check every register
    .inst.n 0xbf10
    .inst.n 0xbf20
    .inst.n 0xbf30
    .inst.n 0xbf40
    cmp r0, #0x11
    bne fail
    cmp r1, #0x22
    bne fail
    cmp r2, #0x33
    bne fail
    cmp r3, #0x44
    bne fail
    cmp r5, #8
    bne fail
    adds r7, #1             @ r7 was 0xFFFFFFFF
    bne fail
    ldr r0, =0x600D600D
    str r0, [r4]
fail:
    udf #0

.thumb_func
HardFault_Handler:
    ldr r4, =0x20000000
    ldr r0, =0xBAD0BAD0
    str r0, [r4]
    udf #0
.ltorg
