// A benchmark: copy a 96-byte buffer back and forth, 86 times.
//
// It fills buffer A with pseudo-random words, then copies A to B, B to A,
// and so on, adding the pass number to every word as it goes (so no pass
// is the same as the one before). Then it checksums A and stores:
//
//   0x2000_0000  the pass word, 0x600D600D (0xBAD0BAD0 if a check failed)
//   0x2000_0004  the checksum of A
//
// The two buffers together are 192 bytes, small enough for a data cache
// to hold, so after the first pass every access can hit. memcopy_long does
// about the same amount of copying on buffers too big for a cache to hold.

#include <stdint.h>

#define RESULT   (*(volatile uint32_t *)0x20000000)
#define CHECKSUM (*(volatile uint32_t *)0x20000004)

#define N      24    // words per buffer (96 bytes)
#define PASSES 86

// The buffers are at fixed addresses, not C arrays: a large array in .bss
// would be zeroed by startup.s first, a copy loop of its own. B follows
// A directly, so the two never compete for the same cache lines.
#define A ((uint32_t *)0x20001000)
#define B ((uint32_t *)0x20001060)

// One pass: dst[i] = src[i] + add, a word at a time.
static void __attribute__((noinline))
copy_words(uint32_t *dst, const uint32_t *src, int n, uint32_t add)
{
    for (int i = 0; i < n; i++) {
        dst[i] = src[i] + add;
    }
}

int main(void)
{
    // A linear congruential generator (Numerical Recipes' constants).
    uint32_t x = 12345;
    uint32_t sum_before = 0;
    for (int i = 0; i < N; i++) {
        x = x * 1664525u + 1013904223u;
        A[i] = x;
        sum_before += x;
    }

    // An even number of passes: the last one copies B back into A.
    for (int p = 0; p < PASSES; p++) {
        if (p % 2 == 0) {
            copy_words(B, A, N, p);
        } else {
            copy_words(A, B, N, p);
        }
    }

    // Every word gained 0 + 1 + ... + (PASSES - 1) on the way.
    // The checksum (a rotate and XOR) depends on every word and its place;
    // the plain sum checks the copies against what was added.
    uint32_t added = (PASSES * (PASSES - 1)) / 2;
    uint32_t sum = 0;
    uint32_t sum_after = 0;
    for (int i = 0; i < N; i++) {
        sum = (sum << 1 | sum >> 31) ^ A[i];
        sum_after += A[i];
    }

    CHECKSUM = sum;
    RESULT = (sum_after == sum_before + N * added) ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
