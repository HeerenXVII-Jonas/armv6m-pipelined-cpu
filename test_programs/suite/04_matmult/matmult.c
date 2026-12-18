// A benchmark: multiply two 16x16 matrices of 32-bit integers, C = A x B.
//
// A and B are filled with small pseudo-random numbers; the product is
// computed the textbook way (row of A times column of B), so B is read
// down its columns, 64 bytes apart. Then the program checks C two ways:
// each row of C must sum to that row of A times B's row sums. It stores:
//
//   0x2000_0000  the pass word, 0x600D600D (0xBAD0BAD0 if a check failed)
//   0x2000_0004  a checksum of C
//
// The three matrices are 1 KiB each, one after another.

#include <stdint.h>

#define RESULT   (*(volatile uint32_t *)0x20000000)
#define CHECKSUM (*(volatile uint32_t *)0x20000004)

#define N 16

typedef uint32_t matrix[N][N];

// Fixed addresses, not C arrays: a large array in .bss would be zeroed by
// startup.s first, a loop of its own.
#define A (*(matrix *)0x20001000)
#define B (*(matrix *)0x20001400)
#define C (*(matrix *)0x20001800)

static void __attribute__((noinline)) multiply(matrix c, matrix a, matrix b)
{
    for (int i = 0; i < N; i++) {
        for (int j = 0; j < N; j++) {
            uint32_t sum = 0;
            for (int k = 0; k < N; k++) {
                sum += a[i][k] * b[k][j];
            }
            c[i][j] = sum;
        }
    }
}

int main(void)
{
    // A linear congruential generator (Numerical Recipes' constants).
    uint32_t x = 141;
    for (int i = 0; i < N; i++) {
        for (int j = 0; j < N; j++) {
            x = x * 1664525u + 1013904223u;
            A[i][j] = x >> 24;
            x = x * 1664525u + 1013904223u;
            B[i][j] = x >> 24;
        }
    }

    multiply(C, A, B);

    // Row i of C sums to sum over k of A[i][k] * (row k of B's sum).
    uint32_t brow[N];
    for (int k = 0; k < N; k++) {
        brow[k] = 0;
        for (int j = 0; j < N; j++) {
            brow[k] += B[k][j];
        }
    }
    int ok = 1;
    uint32_t sum = 0;
    for (int i = 0; i < N; i++) {
        uint32_t want = 0, got = 0;
        for (int k = 0; k < N; k++) {
            want += A[i][k] * brow[k];
        }
        for (int j = 0; j < N; j++) {
            got += C[i][j];
            sum = (sum << 1 | sum >> 31) ^ C[i][j];
        }
        if (got != want) {
            ok = 0;
        }
    }

    CHECKSUM = sum;
    RESULT = ok ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
