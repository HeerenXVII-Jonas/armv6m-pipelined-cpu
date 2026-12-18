// A benchmark: insertion sort of 80 records of 12 bytes each, by key.
//
// Each record has a key, an id, and a value made from its id. The program
// fills the table with pseudo-random keys (many repeat), sorts it, then
// checks that the keys are in order, that records with the same key kept
// their original order (insertion sort is stable), and that every record
// still holds its own value. It stores:
//
//   0x2000_0000  the pass word, 0x600D600D (0xBAD0BAD0 if a check failed)
//   0x2000_0004  a checksum of the sorted ids
//
// A record is 12 bytes, so many of them straddle two cache lines.

#include <stdint.h>

#define RESULT   (*(volatile uint32_t *)0x20000000)
#define CHECKSUM (*(volatile uint32_t *)0x20000004)

#define N 80

struct record {
    uint32_t key;
    uint32_t id;
    uint32_t value;
};

// The table is at a fixed address, not a C array: a large array in .bss
// would be zeroed by startup.s first, a loop of its own.
#define TABLE ((struct record *)0x20001000)

static uint32_t value_of(uint32_t id)
{
    return (id << 16) ^ (id * 2654435761u);
}

static void __attribute__((noinline)) sort(struct record *r, int n)
{
    for (int i = 1; i < n; i++) {
        uint32_t key = r[i].key, id = r[i].id, value = r[i].value;
        int j = i - 1;
        while (j >= 0 && r[j].key > key) {
            r[j + 1].key = r[j].key;
            r[j + 1].id = r[j].id;
            r[j + 1].value = r[j].value;
            j--;
        }
        r[j + 1].key = key;
        r[j + 1].id = id;
        r[j + 1].value = value;
    }
}

int main(void)
{
    // A linear congruential generator (Numerical Recipes' constants); the
    // keys are its top 5 bits, so there are only 32 different ones.
    uint32_t x = 2024;
    for (uint32_t i = 0; i < N; i++) {
        x = x * 1664525u + 1013904223u;
        TABLE[i].key = x >> 27;
        TABLE[i].id = i;
        TABLE[i].value = value_of(i);
    }

    sort(TABLE, N);

    int ok = 1;
    uint32_t sum = 0;
    for (int i = 0; i < N; i++) {
        if (TABLE[i].value != value_of(TABLE[i].id)) {
            ok = 0;
        }
        if (i > 0 && (TABLE[i - 1].key > TABLE[i].key ||
                      (TABLE[i - 1].key == TABLE[i].key && TABLE[i - 1].id > TABLE[i].id))) {
            ok = 0;
        }
        sum = (sum << 1 | sum >> 31) ^ TABLE[i].id;
    }

    CHECKSUM = sum;
    RESULT = ok ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
