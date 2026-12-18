// CoreMark (EEMBC, https://github.com/eembc/coremark, Apache License 2.0:
// see LICENSE.md), one iteration of the 2K performance run.
//
// `just compile` builds one .c, so this file includes CoreMark's sources,
// unchanged, and our port (core_portme.h, core_portme.c). CoreMark checks
// its own results against the known CRCs for these seeds. It stores:
//
//   0x2000_0000  the pass word, 0x600D600D, if CoreMark validated its run
//                (0xBAD0BAD0 if it didn't)
//   0x2000_0004  the cycles of the timed part (from the cycle counter)
//   0x2000_0008  the iterations (1)
//
// Score: CoreMark/MHz = iterations * 1,000,000 / cycles. This is not an
// official CoreMark result (that needs a run of at least 10 seconds); it is
// comparable between versions of our core, and roughly with the 2.33
// CoreMark/MHz that ARM gives for Cortex-M0.
#include "core_portme.c"
#include "core_list_join.c"
#include "core_matrix.c"
#include "core_state.c"
#include "core_util.c"
#include "core_main.c"
