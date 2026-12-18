/*
 * CoreMark port for our core: timing from the cycle counter, results in the
 * reserved words at the start of SRAM. Based on EEMBC's
 * barebones/core_portme.c (Apache License 2.0, see LICENSE.md).
 */
#include "coremark.h"
#include "core_portme.h"

volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

#define COUNTER_COUNT (*(volatile ee_u32 *)0x40002000u)

#define RESULT_WORD  (*(volatile ee_u32 *)0x20000000u)  /* pass word */
#define RESULT_TICKS (*(volatile ee_u32 *)0x20000004u)  /* cycles of the timed part */
#define RESULT_ITERS (*(volatile ee_u32 *)0x20000008u)  /* iterations */

static CORETIMETYPE start_time_val, stop_time_val;

void
start_time(void)
{
    start_time_val = COUNTER_COUNT;
}

void
stop_time(void)
{
    stop_time_val = COUNTER_COUNT;
}

CORE_TICKS
get_time(void)
{
    return stop_time_val - start_time_val;
}

/* One tick per "second": CoreMark wants a run of at least 10 s for an
 * official score, which a simulation can't give, and would otherwise count
 * that as an error. Our score is iterations per million cycles
 * (CoreMark/MHz), worked out from RESULT_TICKS and RESULT_ITERS, and is not
 * an official CoreMark result. */
secs_ret
time_in_secs(CORE_TICKS ticks)
{
    return (secs_ret)ticks;
}

ee_u32 default_num_contexts = 1;

/* ee_printf prints nothing (there's no console). It only watches for the
 * lines that say whether CoreMark's self-check passed. */
static int validated, errors;

static int
starts_with(const char *s, const char *prefix)
{
    while (*prefix)
    {
        if (*s++ != *prefix++)
            return 0;
    }
    return 1;
}

int
ee_printf(const char *fmt, ...)
{
    const char *s;
    if (starts_with(fmt, "Correct operation validated"))
        validated = 1;
    for (s = fmt; *s; s++)
    {
        if (starts_with(s, "ERROR") || starts_with(s, "Errors detected")
            || starts_with(s, "Cannot validate"))
            errors = 1;
    }
    return 0;
}

void
portable_init(core_portable *p, int *argc, char *argv[])
{
    (void)argc;
    (void)argv;
    RESULT_WORD = 0;
    if (sizeof(ee_ptr_int) != sizeof(ee_u8 *))
        errors = 1;
    if (sizeof(ee_u32) != 4)
        errors = 1;
    p->portable_id = 1;
}

void
portable_fini(core_portable *p)
{
    p->portable_id = 0;
    RESULT_TICKS = get_time();
    RESULT_ITERS = ITERATIONS;
    RESULT_WORD  = (validated && !errors) ? 0x600D600Du : 0xBAD0BAD0u;
}
