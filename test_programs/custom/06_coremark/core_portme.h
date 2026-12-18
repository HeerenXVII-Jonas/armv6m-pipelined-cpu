/*
 * CoreMark port for our core (ARMv6-M, no C library, no FPU).
 * Based on EEMBC's barebones/core_portme.h (Apache License 2.0, see
 * LICENSE.md). Ticks are cycles from the cycle counter at 0x4000_2000.
 */
#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#include <stddef.h>
#include <stdint.h>

#define HAS_FLOAT  0
#define HAS_TIME_H 0
#define USE_CLOCK  0
#define HAS_STDIO  0
#define HAS_PRINTF 0   /* ee_printf is ours (core_portme.c): it prints nothing */

#define COMPILER_VERSION "GCC" __VERSION__
#define COMPILER_FLAGS   "-mcpu=cortex-m0 -mthumb -Os (just compile)"
#define MEM_LOCATION     "STATIC"

typedef signed short   ee_s16;
typedef unsigned short ee_u16;
typedef int32_t        ee_s32;
typedef unsigned char  ee_u8;
typedef uint32_t       ee_u32;
typedef ee_u32         ee_ptr_int;
typedef size_t         ee_size_t;

#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x)-1) & ~3))

#define CORETIMETYPE ee_u32
typedef ee_u32 CORE_TICKS;

#define SEED_METHOD SEED_VOLATILE
#define MEM_METHOD  MEM_STATIC

#define MULTITHREAD 1
#define USE_PTHREAD 0
#define USE_FORK    0
#define USE_SOCKET  0

#define MAIN_HAS_NOARGC   1
#define MAIN_HAS_NORETURN 0

typedef struct CORE_PORTABLE_S
{
    ee_u8 portable_id;
} core_portable;

extern ee_u32 default_num_contexts;

void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);

/* The 2K performance run: seeds 0, 0, 0x66, 2000 bytes of data. Its known
 * CRCs let CoreMark check its own results ("Correct operation validated"). */
#define PERFORMANCE_RUN 1

/* Iterations are fixed (CoreMark would otherwise time itself for 10 s). One
 * takes several hundred thousand cycles. */
#ifndef ITERATIONS
#define ITERATIONS 1
#endif

#endif /* CORE_PORTME_H */
