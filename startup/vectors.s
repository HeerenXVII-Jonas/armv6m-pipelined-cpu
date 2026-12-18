@ The vector table (ARM ARM §B1.5.3), at address 0, where the core reads
@ it: the initial SP, then the address of each exception's handler, by
@ exception number. `just assemble` and `just compile` link it in front of
@ every program.
@
@ A program gives a handler by defining a global function with its name
@ (in assembly, `.global SVC_Handler` and `.thumb_func` before the label;
@ in C, `void SVC_Handler(void)`). Every handler a program doesn't define
@ is Default_Handler, which halts (`udf #0`): an exception nobody expected
@ ends the run.

    .syntax unified
    .cpu cortex-m0
    .thumb

    .section .vectors, "a", %progbits
    .global Vector_Table
Vector_Table:
    .word   __stack_top             @ 0x00  initial SP (the top of SRAM)
    .word   __program_start + 1     @ 0x04  1  Reset: the program's first instruction
    .word   Default_Handler         @ 0x08  2  NMI (this core has none)
    .word   HardFault_Handler       @ 0x0C  3  HardFault
    .word   0, 0, 0, 0, 0, 0, 0     @ 0x10  4-10 reserved
    .word   SVC_Handler             @ 0x2C  11 SVCall
    .word   0, 0                    @ 0x30  12-13 reserved
    .word   Default_Handler         @ 0x38  14 PendSV (this core has none)
    .word   SysTick_Handler         @ 0x3C  15 SysTick
    .word   IRQ0_Handler            @ 0x40  16 IRQ0 (the testbench)
    .word   IRQ1_Handler            @ 0x44  17 IRQ1 (the cycle counter)
    .word   IRQ2_Handler            @ 0x48  18 IRQ2 (the testbench)

    .section .text.default, "ax", %progbits
    .global Default_Handler
    .thumb_func
Default_Handler:
    udf     #0                      @ halt

    .weak   HardFault_Handler
    .thumb_set HardFault_Handler, Default_Handler
    .weak   SVC_Handler
    .thumb_set SVC_Handler, Default_Handler
    .weak   SysTick_Handler
    .thumb_set SysTick_Handler, Default_Handler
    .weak   IRQ0_Handler
    .thumb_set IRQ0_Handler, Default_Handler
    .weak   IRQ1_Handler
    .thumb_set IRQ1_Handler, Default_Handler
    .weak   IRQ2_Handler
    .thumb_set IRQ2_Handler, Default_Handler
