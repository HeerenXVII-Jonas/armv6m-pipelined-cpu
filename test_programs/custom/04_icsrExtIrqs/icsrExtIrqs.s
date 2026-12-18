@ Verifies all 5 pendable exceptions (PendSV #14, SysTick #15, IRQ0 #16, IRQ1 #17, IRQ2 #18)
@ simultaneously with external testbench stimulus (.irqs), VTOR relocation in Code, and ICSR:
@   - Masks interrupts (CPSID i) and relocates VTOR to Reloc_Vectors (128-byte aligned in Code)
@   - Triggers external IRQ0 and IRQ2 pulses via .irqs at PC = 0x0000_0080
@   - Verifies ICSR reports ISRPENDING=1 and VECTPENDING=16 (IRQ0 beats IRQ2)
@   - Pends IRQ1 (cycle_counter), SysTick (ICSR.PENDSTSET), and PendSV (ICSR.PENDSVSET)
@   - Unmasks (CPSIE i) and verifies exact dispatch order 14 -> 15 -> 16 -> 17 -> 18 (0x45678)

    .syntax unified
    .cpu cortex-m0
    .thumb
    .section .text

    .global __program_start
    .thumb_func
__program_start:
    cpsid   i
    ldr     r0, =0xE000ED08         @ SCB_VTOR
    ldr     r1, =Reloc_Vectors
    str     r1, [r0]
    movs    r4, #0                  @ execution order accumulator
    b       Irq_Trigger_PC

    .org    0x80 - 0x4C             @ exact linked address 0x0000_0080 for .irqs trigger
Irq_Trigger_PC:
    nop                             @ 0x0000_0080: .irqs fires irq0 and irq2 here!
    nop
    nop
    nop
    nop

    @ Check ICSR: IRQ0 (#16) and IRQ2 (#18) are both pending -> ISRPENDING=1, VECTPENDING=16
    ldr     r0, =0xE000ED04         @ SCB_ICSR
    ldr     r1, [r0]
    ldr     r2, =((1 << 22) | (16 << 12))
    cmp     r1, r2
    bne     Fail

    @ Fire IRQ1 (#17) from cycle_counter (0x4000_2000)
    ldr     r3, =0x40002000
    movs    r1, #2
    str     r1, [r3, #12]           @ STATUS = 2 (clear)
    movs    r1, #8
    str     r1, [r3, #8]            @ COMPARE = 8
    movs    r1, #1
    str     r1, [r3, #12]           @ STATUS = 1 (enable)
    str     r1, [r3, #4]            @ CLEAR = 1
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop

    @ Set PENDSTSET (bit 26) and PENDSVSET (bit 28)
    ldr     r1, =((1 << 28) | (1 << 26))
    str     r1, [r0]
    ldr     r1, [r0]
    ldr     r2, =((1 << 28) | (1 << 26) | (1 << 22) | (14 << 12))
    cmp     r1, r2
    bne     Fail

    @ Unmask and let all 5 exceptions drain in order: 14 -> 15 -> 16 -> 17 -> 18
    cpsie   i
    dsb
    isb

    ldr     r2, =0x00045678
    cmp     r4, r2
    bne     Fail

    @ All 5 handlers ran in exact order and ICSR must now be 0
    ldr     r1, [r0]
    cmp     r1, #0
    bne     Fail

    ldr     r0, =0x20000000
    ldr     r1, =0x600D600D
    str     r1, [r0]
    udf     #0

Fail:
    ldr     r0, =0x20000000
    ldr     r2, =0xBAD0BEEF
    str     r2, [r0]
    str     r4, [r0, #4]
    udf     #0

    .thumb_func
Reloc_PendSV:
    lsls    r4, r4, #4
    adds    r4, r4, #4
    bx      lr

    .thumb_func
Reloc_SysTick:
    lsls    r4, r4, #4
    adds    r4, r4, #5
    bx      lr

    .thumb_func
Reloc_IRQ0:
    lsls    r4, r4, #4
    adds    r4, r4, #6
    bx      lr

    .thumb_func
Reloc_IRQ1:
    ldr     r0, =0x4000200C
    movs    r1, #2
    str     r1, [r0]                @ clear cycle_counter IRQ1
    dsb
    lsls    r4, r4, #4
    adds    r4, r4, #7
    bx      lr

    .thumb_func
Reloc_IRQ2:
    lsls    r4, r4, #4
    adds    r4, r4, #8
    bx      lr

    .ltorg

    .org    0x200 - 0x4C            @ exact linked address 0x0000_0200 (128-byte aligned)
Reloc_Vectors:
    .word   0x20004000              @ 0: initial SP
    .word   Default_Handler         @ 1: Reset
    .word   Default_Handler         @ 2: NMI
    .word   Default_Handler         @ 3: HardFault
    .word   0, 0, 0, 0, 0, 0, 0     @ 4-10: reserved
    .word   Default_Handler         @ 11: SVCall
    .word   0, 0                    @ 12-13: reserved
    .word   Reloc_PendSV            @ 14: PendSV
    .word   Reloc_SysTick           @ 15: SysTick
    .word   Reloc_IRQ0              @ 16: IRQ0
    .word   Reloc_IRQ1              @ 17: IRQ1
    .word   Reloc_IRQ2              @ 18: IRQ2
