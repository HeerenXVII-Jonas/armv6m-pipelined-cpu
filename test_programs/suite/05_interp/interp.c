// A benchmark: a small bytecode interpreter (a stack machine) running a
// program that adds up the Collatz sequence lengths of 1 through 12.
//
// The bytecode is a const array, so it's in Code, and the interpreter
// reads it as data while it fetches its own instructions from Code too.
// The interpreter's operand stack and variables are in SRAM. It stores:
//
//   0x2000_0000  the pass word, 0x600D600D (0xBAD0BAD0 if a check failed)
//   0x2000_0004  the bytecode program's result: the total of the lengths
//   0x2000_0008  how many bytecode instructions the interpreter ran

#include <stdint.h>

#define RESULT   (*(volatile uint32_t *)0x20000000)
#define OUTPUT   (*(volatile uint32_t *)0x20000004)
#define EXECUTED (*(volatile uint32_t *)0x20000008)

// The bytecode: one byte of opcode, and for some, one byte of operand.
enum {
    PUSH,   // operand: a small number; push it
    LOAD,   // operand: a variable; push its value
    STORE,  // operand: a variable; pop into it
    ADD,    // pop b, pop a, push a + b
    MUL,    // pop b, pop a, push a * b
    SHR,    // pop a, push a >> 1
    AND1,   // pop a, push a & 1
    EQ,     // pop b, pop a, push a == b
    JZ,     // operand: a target; pop a, jump if a == 0
    JMP,    // operand: a target; jump
    HALT,   // stop; the result is variable 0
};

// Variables: 0 total, 1 n, 2 x, 3 steps.
enum { TOTAL, NUM, X, STEPS };

#define LIMIT 12

static const uint8_t program[] = {
    /*  0 */ PUSH, 0, STORE, TOTAL,
    /*  4 */ PUSH, 1, STORE, NUM,
    // outer: while n != LIMIT + 1
    /*  8 */ LOAD, NUM, PUSH, LIMIT + 1, EQ, JZ, 17, HALT, 0,
    // 17: x = n, steps = 0
    /* 17 */ LOAD, NUM, STORE, X, PUSH, 0, STORE, STEPS,
    // 25: inner: while x != 1
    /* 25 */ LOAD, X, PUSH, 1, EQ, JZ, 34, JMP, 67,
    // 34: if x & 1: x = 3x + 1, else x = x >> 1
    /* 34 */ LOAD, X, AND1, JZ, 52,
    /* 39 */ LOAD, X, PUSH, 3, MUL, PUSH, 1, ADD, STORE, X, JMP, 57,
    /* 51 */ HALT,
    /* 52 */ LOAD, X, SHR, STORE, X,
    // 57: steps = steps + 1
    /* 57 */ LOAD, STEPS, PUSH, 1, ADD, STORE, STEPS, JMP, 25,
    /* 66 */ HALT,
    // 67: total = total + steps; n = n + 1
    /* 67 */ LOAD, TOTAL, LOAD, STEPS, ADD, STORE, TOTAL,
    /* 74 */ LOAD, NUM, PUSH, 1, ADD, STORE, NUM, JMP, 8,
};

static uint32_t stack[16];
static uint32_t vars[4];
static uint32_t executed;

static uint32_t __attribute__((noinline)) run(const uint8_t *code)
{
    uint32_t *sp = stack;  // the next free slot
    unsigned pc = 0;
    for (;;) {
        uint8_t op = code[pc];
        uint32_t a, b;
        executed++;
        switch (op) {
        case PUSH:  *sp++ = code[pc + 1]; pc += 2; break;
        case LOAD:  *sp++ = vars[code[pc + 1]]; pc += 2; break;
        case STORE: vars[code[pc + 1]] = *--sp; pc += 2; break;
        case ADD:   b = *--sp; a = *--sp; *sp++ = a + b; pc += 1; break;
        case MUL:   b = *--sp; a = *--sp; *sp++ = a * b; pc += 1; break;
        case SHR:   a = *--sp; *sp++ = a >> 1; pc += 1; break;
        case AND1:  a = *--sp; *sp++ = a & 1; pc += 1; break;
        case EQ:    b = *--sp; a = *--sp; *sp++ = (a == b); pc += 1; break;
        case JZ:    a = *--sp; pc = (a == 0) ? code[pc + 1] : pc + 2; break;
        case JMP:   pc = code[pc + 1]; break;
        default:    return vars[TOTAL];  // HALT
        }
    }
}

int main(void)
{
    uint32_t total = run(program);

    // The same sum, computed directly.
    uint32_t want = 0;
    for (uint32_t n = 1; n <= LIMIT; n++) {
        uint32_t x = n;
        while (x != 1) {
            x = (x & 1) ? 3 * x + 1 : x >> 1;
            want++;
        }
    }

    OUTPUT = total;
    EXECUTED = executed;
    RESULT = (total == want) ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
