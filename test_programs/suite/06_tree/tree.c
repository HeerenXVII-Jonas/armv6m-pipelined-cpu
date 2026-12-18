// A benchmark: a binary search tree of 128 nodes, built, searched, and
// walked in order.
//
// The nodes come from a pool of 128 16-byte nodes (2 KiB), handed out in
// a scrambled order, so nodes that are near each other in the tree are
// scattered through the pool, as they would be after a program has run
// for a while. The program inserts 128 pseudo-random keys (a repeated key
// counts once), looks up 128 more keys (some there, some not), then walks
// the tree in order, checking that the keys come out sorted. It stores:
//
//   0x2000_0000  the pass word, 0x600D600D (0xBAD0BAD0 if a check failed)
//   0x2000_0004  how many different keys the tree holds
//   0x2000_0008  how many lookups found their key
//   0x2000_000c  a checksum of the keys, in order

#include <stdint.h>

#define RESULT   (*(volatile uint32_t *)0x20000000)
#define COUNT    (*(volatile uint32_t *)0x20000004)
#define FOUND    (*(volatile uint32_t *)0x20000008)
#define CHECKSUM (*(volatile uint32_t *)0x2000000c)

#define N 128

struct node {
    uint32_t key;
    uint32_t value;
    struct node *left;
    struct node *right;
};

// The pool is at a fixed address, not a C array: a large array in .bss
// would be zeroed by startup.s first, a loop of its own.
#define POOL ((struct node *)0x20001000)

static unsigned allocated;

// The next free node: pool slot (n * 77) % 128 for the nth node, which
// visits every slot once (77 is odd), in a scrambled order.
static struct node *new_node(uint32_t key)
{
    struct node *p = &POOL[(allocated * 77) & (N - 1)];
    allocated++;
    p->key = key;
    p->value = key ^ 0x5a5a5a5a;
    p->left = 0;
    p->right = 0;
    return p;
}

static struct node *__attribute__((noinline)) insert(struct node *root, uint32_t key)
{
    if (!root) {
        return new_node(key);
    }
    struct node *p = root;
    for (;;) {
        if (key == p->key) {
            return root;
        }
        struct node **next = (key < p->key) ? &p->left : &p->right;
        if (!*next) {
            *next = new_node(key);
            return root;
        }
        p = *next;
    }
}

static struct node *__attribute__((noinline)) find(struct node *p, uint32_t key)
{
    while (p && p->key != key) {
        p = (key < p->key) ? p->left : p->right;
    }
    return p;
}

// The in-order walk: counts the nodes, checks the order and each node's
// value, and folds the keys into the checksum.
static uint32_t count, sum, last;
static int ok = 1;

static void __attribute__((noinline)) walk(struct node *p)
{
    if (!p) {
        return;
    }
    walk(p->left);
    if ((count > 0 && p->key <= last) || p->value != (p->key ^ 0x5a5a5a5a)) {
        ok = 0;
    }
    last = p->key;
    count++;
    sum = (sum << 1 | sum >> 31) ^ p->key;
    walk(p->right);
}

int main(void)
{
    // A linear congruential generator (Numerical Recipes' constants). Keys
    // are 9 bits, so some repeat.
    uint32_t x = 7;
    struct node *root = 0;
    for (int i = 0; i < N; i++) {
        x = x * 1664525u + 1013904223u;
        root = insert(root, x >> 23);
    }
    uint32_t found = 0;
    for (int i = 0; i < N; i++) {
        x = x * 1664525u + 1013904223u;
        if (find(root, x >> 23)) {
            found++;
        }
    }
    walk(root);
    if (count != allocated) {
        ok = 0;
    }

    COUNT = count;
    FOUND = found;
    CHECKSUM = sum;
    RESULT = ok ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
