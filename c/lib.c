// The two C library functions gcc calls on its own, without the program
// asking: memcpy, to copy a large struct or array, and memset, to zero
// one (e.g. `int a[20] = {0};`). There's no C library here (the build uses
// -nostdlib), so they're defined here, and every program is linked with
// them.
//
// They copy and set a byte at a time: simple, not fast. gcc turns loops
// like these into calls to memcpy and memset, which here would call
// themselves forever, so these two are compiled without that
// (no-tree-loop-distribute-patterns). Programs keep it.

#include <stddef.h>

#define NO_LIBRARY_CALLS __attribute__((optimize("no-tree-loop-distribute-patterns")))

NO_LIBRARY_CALLS void *memcpy(void *dest, const void *src, size_t n)
{
    unsigned char *d = dest;
    const unsigned char *s = src;
    while (n--) {
        *d++ = *s++;
    }
    return dest;
}

NO_LIBRARY_CALLS void *memset(void *dest, int c, size_t n)
{
    unsigned char *d = dest;
    while (n--) {
        *d++ = (unsigned char)c;
    }
    return dest;
}
