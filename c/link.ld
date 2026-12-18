/* Linker script for C programs.
 *
 * Code (read-only) at 0x0000_0000, 32 KiB, and SRAM at 0x2000_0000, 16 KiB
 * (program_tb's default CODE_SIZE and SRAM_SIZE).
 *
 *   Code:  the vector table (startup/vectors.s) at address 0, startup.s
 *          (where the reset vector points), then the program's code and
 *          constants, then the initial values of its initialized globals,
 *          which startup.s copies to SRAM.
 *   SRAM:  0x2000_0000-0x2000_000F (four words) is reserved: the linker
 *          puts nothing there, so a program can store its results there
 *          (the pass word, for one) without hitting a variable. Then the
 *          globals: .data (initialized) and .bss (zeroed by startup.s).
 *          The stack is at the top, growing down from 0x2000_4000, where
 *          reset sets SP.
 *
 * Nothing checks that the stack doesn't grow down into the globals.
 */

ENTRY(_start)

__stack_top = 0x20004000;  /* the initial SP, in the vector table */

MEMORY
{
    CODE     (rx) : ORIGIN = 0x00000000, LENGTH = 32K
    RESERVED (rw) : ORIGIN = 0x20000000, LENGTH = 16
    SRAM     (rw) : ORIGIN = 0x20000010, LENGTH = 16K - 16
}

SECTIONS
{
    .text :
    {
        KEEP(*(.vectors))      /* vectors.s: must be first, at address 0 */
        __program_start = .;
        KEEP(*(.text.reset))   /* startup.s: the reset vector points here */
        *(.text .text.*)       /* main (gcc puts it in .text.startup) and the rest */
        *(.rodata .rodata.*)   /* constants (const arrays, strings) */
        . = ALIGN(4);
    } > CODE = 0x00de         /* fill gaps (alignment) with udf #0, the halt marker */

    /* Initialized globals: their place is in SRAM, their initial values in
     * Code, right after .text (AT > CODE). */
    .data : ALIGN(4)
    {
        __data_start = .;
        *(.data .data.*)
        . = ALIGN(4);
        __data_end = .;
    } > SRAM AT > CODE
    __data_load = LOADADDR(.data);

    /* Zeroed globals: only their place, in SRAM (NOLOAD: nothing in Code). */
    .bss (NOLOAD) : ALIGN(4)
    {
        __bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > SRAM

    /* Sections the program doesn't need. */
    /DISCARD/ : { *(.ARM.attributes) *(.comment) *(.ARM.exidx*) *(.ARM.extab*) }
}
