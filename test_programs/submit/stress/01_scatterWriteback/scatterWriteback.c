// Stress program 1: scattered accesses over 224 blocks (68 bytes apart, in a
// scrambled order), far more than any allowed cache can hold, so almost every
// access misses.
//
// It mixes word read-modify-write (dirty lines to write back)
// with byte and halfword stores to uncached lines, then checks every word.
// The result words are left dirty in a write-back cache, so they also test
// the flush before halt.

// in total there are N = 224 slots, each one word, and are STRIDE apart (68 bytes) 
// starting at BASE address on the chip, each cache block is 16 bytes, so every slot is in a different block. 

// Each for loop jumps by a fixed step and wraps around at 224,no factor of 224 is available, so every slot is visited only once per loop.
// advance() wraps with a subtraction because the core has no divide instruction. Each loop uses a different step. 

// Loop Order: 
// 1. Init - keeps an eye on store misses, starts off storing a starting value which then goes straight into memory 
// 2. Pass 1 - loads, computes v*3 + i, then stores. Looks for dirty blocks and writebacks. On condition if there are load misses, store hits, block becomes dirty
// 3. Pass 2 - stores top byte (1 byte). Looks for partial writes 
// 4. Pass 3 - stores lower half (2 bytes). Looks for partial writes 
// 5. Check - checks whether resulting data survived, mostly looking at load misses for this conditiion. 

// Self checker function - expected(s): 

// expected calculates what the slot s should have been using only the slot number. 
// apply the same 4 changes in order, never relying on an earlier read from memory. 
// This is the golden model that the other loops will compare to. 
// The number of wrong slots goes to 0x2000_0004, and 0x2000_0000 gets 0x600D_600D on a pass or 0xBAD0BAD0 on a fail.


typedef unsigned int   u32;
typedef unsigned short u16;
typedef unsigned char  u8;

#define BASE   0x20000040u
#define N      224u
#define STRIDE 68u

#define SLOT(s) ((volatile u32 *)(BASE + (s) * STRIDE))


static inline u32 advance(u32 i, u32 step) {
  i += step;
  if (i >= N) i -= N;   // step < N, so one subtract is enough
  return i;
}

// The value slot s must hold at the end.
static u32 expected(u32 s) {
  u32 v = s * 0x9E3779B1u + 0x12345u;
  v = v * 3u + s;
  v = (v & 0x00FFFFFFu) | (((s ^ 0xA5u) & 0xFFu) << 24);
  v = (v & 0xFFFF0000u) | ((s * 7u + 0x1357u) & 0xFFFFu);
  return v;
}

int main(void) {
  u32 i;

  i = 0;
  for (u32 k = 0; k < N; k++) {                // init: word stores
    *SLOT(i) = i * 0x9E3779B1u + 0x12345u;
    i = advance(i, 97);
  }

  i = 0;
  for (u32 k = 0; k < N; k++) {                // pass 1: word read-modify-write
    volatile u32 *p = SLOT(i);
    *p = *p * 3u + i;
    i = advance(i, 101);
  }

  i = 0;
  for (u32 k = 0; k < N; k++) {                // pass 2: byte store
    *(volatile u8 *)((u32)SLOT(i) + 3) = (u8)(i ^ 0xA5u);
    i = advance(i, 103);
  }

  i = 0;
  for (u32 k = 0; k < N; k++) {                // pass 3: halfword store
    *(volatile u16 *)SLOT(i) = (u16)(i * 7u + 0x1357u);
    i = advance(i, 109);
  }

  u32 bad = 0;
  i = 0;
  for (u32 k = 0; k < N; k++) {                // check, in yet another order
    if (*SLOT(i) != expected(i)) bad++;
    i = advance(i, 111);


  }

  // extra extra sure - what if you have 2 stores back to back hit and they stay dirty? 
  // Well then the stores only reach memory if the core writes dirty lines back before it halts: 

  (void)* (volatile u32 *) 0x20000000; 

  *(volatile u32 *)0x20000004 = bad;
  *(volatile u32 *)0x20000000 = (bad == 0) ? 0x600D600Du : 0xBAD0BAD0u;
  return 0;
}
