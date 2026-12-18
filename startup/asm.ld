/* Linker script for assembly programs (`just assemble`).
 *
 * Code (read-only) at 0x0000_0000, 32 KiB (program_tb's default CODE_SIZE):
 * the vector table (startup/vectors.s), then the program, in the order it's
 * written, then Default_Handler. The reset vector is the program's first
 * instruction, and the initial SP is the top of the default 16 KiB of SRAM,
 * 0x2000_4000.
 */

MEMORY
{
    CODE (rx) : ORIGIN = 0x00000000, LENGTH = 64K  /* checked against CODE_SIZE when it runs */
}

__stack_top = 0x20004000;

SECTIONS
{
    .text :
    {
        KEEP(*(.vectors))      /* vectors.s: must be first, at address 0 */
        __program_start = .;
        *(.text)               /* the program */
        *(.text.*)             /* Default_Handler */
    } > CODE = 0x00de         /* fill gaps (alignment) with udf #0, the halt marker */

    /DISCARD/ : { *(.ARM.attributes) *(.comment) }
}
