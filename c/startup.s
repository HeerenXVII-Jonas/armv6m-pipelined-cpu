@ Startup code for C programs. The linker script (link.ld) puts it right
@ after the vector table (startup/vectors.s), whose reset vector points
@ here.
@
@ SP needs no setting up: reset loads it from the vector table,
@ 0x2000_4000, the top of SRAM, and the stack grows down from there.
@ Before calling main, this does what C promises about global variables:
@
@   1. copies the initial values of the initialized ones (.data) from
@      Code, where the linker put them, to their places in SRAM;
@   2. zeroes the rest (.bss).
@
@ Then it calls main and, when main returns, halts. (`udf #0`, the
@ halfword 0xde00, is the halt marker every test program ends with.)

    .syntax unified
    .cpu cortex-m0
    .thumb

    .section .text.reset, "ax", %progbits
    .global _start
    .thumb_func
_start:
    @ 1. Copy .data: a word at a time, from __data_load (in Code) to
    @ __data_start up to __data_end (in SRAM).
    ldr     r0, =__data_start
    ldr     r1, =__data_end
    ldr     r2, =__data_load
    b       2f
1:  ldr     r3, [r2]
    str     r3, [r0]
    adds    r0, r0, #4
    adds    r2, r2, #4
2:  cmp     r0, r1
    blo     1b

    @ 2. Zero .bss, from __bss_start up to __bss_end.
    ldr     r0, =__bss_start
    ldr     r1, =__bss_end
    movs    r3, #0
    b       4f
3:  str     r3, [r0]
    adds    r0, r0, #4
4:  cmp     r0, r1
    blo     3b

    bl      main
    udf     #0              @ halt

    .ltorg                  @ the addresses the LDRs above load
