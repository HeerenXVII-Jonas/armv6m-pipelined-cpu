@ Feature test: the write buffer of the data cache.
@ A store to SRAM that misses is answered at once and written later. This
@ checks that nothing can tell: loads of a word still in the buffer (every
@ offset of a line), byte and halfword stores merged in the buffer (also the
@ strobe patterns no single AHB transfer has), more stores than the buffer
@ holds, STM/PUSH, a fill that goes ahead of older stores, a dirty victim
@ before a fill that waits, device writes behind buffered stores, code
@ stored to SRAM and run at once, exception stacking, and a halt right after
@ a burst of stores. Pass: 0x600D600D at 0x20000000; on a failure
@ 0xBAD0BAD0 there and the number of the failed check at 0x20000004.
@
@ Data cache: 2 sets x 7 ways x 16 B, write back, write around. Each part
@ uses addresses no load has touched, so its stores miss.

  .syntax unified
  .thumb

  .equ LEDS, 0x40001000

@ r7 counts checks. EXPECT got, want: fail unless got == want.
  .macro EXPECT got, want
  adds r7, #1
  cmp  \got, \want
  beq  1f
  bl   fail
1:
  .endm

  .macro POOL
  b    1f
  .ltorg
1:
  .endm

  .global _start
  .thumb_func
_start:
  movs r7, #0

  @ ---- A: store that misses, then load of that word at once ----
  ldr  r0, =0x20000200
  ldr  r1, =0x11223344
  str  r1, [r0, #0]
  ldr  r2, [r0, #0]
  EXPECT r2, r1
  str  r1, [r0, #20]
  ldr  r2, [r0, #20]
  EXPECT r2, r1
  str  r1, [r0, #40]
  ldr  r2, [r0, #40]
  EXPECT r2, r1
  str  r1, [r0, #60]
  ldr  r2, [r0, #60]
  EXPECT r2, r1
  @ two stores to one word: the newer one wins
  ldr  r3, =0x55667788
  str  r1, [r0, #64]
  str  r3, [r0, #64]
  ldr  r2, [r0, #64]
  EXPECT r2, r3
  @ A, B, A: the second A must not be overtaken by the first
  str  r1, [r0, #80]
  str  r1, [r0, #84]
  str  r3, [r0, #80]
  ldr  r2, [r0, #80]
  EXPECT r2, r3
  POOL

  @ ---- B: byte and halfword stores, merged while the buffer is busy ----
  @ set up words (they miss), evict nothing: these lines are never loaded
  @ before the stores under test
  ldr  r0, =0x20000300
  movs r1, #0
  str  r1, [r0, #0]
  str  r1, [r0, #16]
  str  r1, [r0, #32]
  str  r1, [r0, #48]
  str  r1, [r0, #64]
  str  r1, [r0, #80]
  movs r1, #0x11
  movs r2, #0x22
  movs r3, #0x33
  movs r4, #0x44
  ldr  r5, =0xBEEF
  @ bytes 0,1,2 (0111: a half and a byte)
  str  r4, [r0, #96]            @ keeps the bus busy
  strb r1, [r0, #0]
  strb r2, [r0, #1]
  strb r3, [r0, #2]
  ldr  r6, [r0, #0]
  ldr  r4, =0x00332211
  EXPECT r6, r4
  @ bytes 1,2 (0110: two bytes)
  str  r4, [r0, #100]
  strb r2, [r0, #17]
  strb r3, [r0, #18]
  ldr  r6, [r0, #16]
  ldr  r4, =0x00332200
  EXPECT r6, r4
  @ bytes 3,2,1 (1110)
  str  r4, [r0, #104]
  adds r0, #32
  strb r3, [r0, #3]
  strb r2, [r0, #2]
  strb r1, [r0, #1]
  ldr  r6, [r0, #0]
  subs r0, #32
  ldr  r4, =0x33221100
  EXPECT r6, r4
  @ bytes 0 and 3 (1001), then a half over the top
  str  r4, [r0, #108]
  adds r0, #48
  strb r1, [r0, #0]
  strb r2, [r0, #3]
  strh r5, [r0, #2]
  ldr  r6, [r0, #0]
  subs r0, #48
  ldr  r4, =0xBEEF0011
  EXPECT r6, r4
  @ word, then a byte over it
  str  r4, [r0, #112]
  ldr  r6, =0xAAAAAAAA
  str  r6, [r0, #64]
  adds r0, #64
  strb r1, [r0, #2]
  ldr  r6, [r0, #0]
  subs r0, #64
  ldr  r4, =0xAA11AAAA
  EXPECT r6, r4
  @ two halves make a word
  str  r4, [r0, #116]
  adds r0, #80
  strh r5, [r0, #0]
  strh r5, [r0, #2]
  ldr  r6, [r0, #0]
  subs r0, #80
  ldr  r4, =0xBEEFBEEF
  EXPECT r6, r4
  POOL

  @ ---- C: far more stores than the buffer holds ----
  ldr  r0, =0x20000400
  movs r1, #0
burst:
  str  r1, [r0, r1]
  adds r1, #4
  cmp  r1, #128
  bne  burst
  movs r1, #0
check_burst:
  ldr  r2, [r0, r1]
  EXPECT r2, r1
  adds r1, #4
  cmp  r1, #128
  bne  check_burst
  POOL

  @ ---- D: STM, LDM, PUSH, POP ----
  ldr  r0, =0x20000500
  ldr  r1, =0x01010101
  ldr  r2, =0x02020202
  ldr  r3, =0x03030303
  ldr  r4, =0x04040404
  ldr  r5, =0x05050505
  stm  r0!, {r1-r5}
  stm  r0!, {r1-r5}
  subs r0, #20
  ldm  r0!, {r1-r5}
  ldr  r6, =0x01010101
  EXPECT r1, r6
  ldr  r6, =0x05050505
  EXPECT r5, r6
  ldr  r0, =0x20000700
  mov  sp, r0
  push {r1-r5}
  movs r1, #0
  movs r5, #0
  pop  {r1-r5}
  ldr  r6, =0x01010101
  EXPECT r1, r6
  ldr  r6, =0x05050505
  EXPECT r5, r6
  POOL

  @ ---- E: a load of another line while stores wait ----
  ldr  r0, =0x20000800
  ldr  r1, =0x12345678
  str  r1, [r0, #0]             @ set up the other line
  ldr  r2, =0x9ABCDEF0
  str  r2, [r0, #64]
  str  r2, [r0, #68]
  str  r2, [r0, #72]
  ldr  r3, [r0, #0]             @ miss: may go ahead of the three stores
  EXPECT r3, r1
  ldr  r3, [r0, #72]
  EXPECT r3, r2
  ldr  r3, [r0, #64]
  EXPECT r3, r2
  POOL

  @ ---- F: dirty victim, then a fill that waits for the buffer ----
  ldr  r0, =0x20000900
  ldr  r4, =0x200009E0
dirty:
  ldr  r1, [r0]                 @ allocate
  str  r0, [r0]                 @ hit: dirty
  adds r0, #32
  cmp  r0, r4
  bne  dirty
  ldr  r0, =0x20000B00
  ldr  r1, =0x0F0F0F0F
  str  r1, [r0, #12]            @ miss: buffered
  str  r1, [r0, #28]
  ldr  r2, [r0, #12]            @ writes a dirty line back, then fills
  EXPECT r2, r1
  ldr  r2, [r0, #28]
  EXPECT r2, r1
  ldr  r0, =0x20000900
  ldr  r2, [r0]
  EXPECT r2, r0
  POOL

  @ ---- G: device writes behind buffered stores ----
  ldr  r0, =0x20000C00
  ldr  r3, =LEDS
  movs r1, #5
  str  r1, [r0, #0]
  str  r1, [r0, #16]
  str  r1, [r0, #32]
  str  r1, [r3]                 @ waits for the buffer
  movs r2, #0
  str  r2, [r3]
  ldr  r2, [r0, #32]
  EXPECT r2, r1

  @ ---- H: code stored to SRAM and run at once ----
  ldr  r0, =0x20001000
  ldr  r1, =0x4770202A          @ movs r0, #42 ; bx lr
  str  r2, [r0, #64]
  str  r2, [r0, #96]
  str  r1, [r0, #0]
  dsb
  isb
  adds r0, #1
  blx  r0
  movs r1, #42
  EXPECT r0, r1
  ldr  r0, =0x20001100
  ldr  r1, =0x2007              @ movs r0, #7
  ldr  r2, =0x4770              @ bx lr
  str  r2, [r0, #64]
  str  r2, [r0, #96]
  strh r1, [r0, #0]
  strh r2, [r0, #2]
  dsb
  isb
  adds r0, #1
  blx  r0
  movs r1, #7
  EXPECT r0, r1
  POOL

  @ ---- I: exception stacking through the buffer ----
  ldr  r0, =0x20000F00
  mov  sp, r0
  ldr  r0, =0xA0A0A0A0
  ldr  r1, =0xA1A1A1A1
  ldr  r2, =0xA2A2A2A2
  ldr  r3, =0xA3A3A3A3
  svc  #0
  ldr  r4, =0xA0A0A0A0
  EXPECT r0, r4
  ldr  r4, =0xA3A3A3A3
  EXPECT r3, r4
  ldr  r4, =0x2BAD              @ the handler ran
  mov  r5, r9
  EXPECT r5, r4

  @ ---- J: halt right behind a burst: the pass word goes last ----
  ldr  r0, =0x20000D00
  str  r0, [r0, #0]
  str  r0, [r0, #16]
  str  r0, [r0, #32]
  ldr  r0, =0x20000000
  ldr  r1, =0x600D600D
  str  r1, [r0]
  udf  #0

fail:
  ldr  r0, =0x20000000
  ldr  r1, =0xBAD0BAD0
  str  r1, [r0]
  str  r7, [r0, #4]
  udf  #0

  .global SVC_Handler
  .thumb_func
SVC_Handler:
  ldr  r0, [sp, #0]             @ the stacked r0, just stored
  ldr  r1, =0xA0A0A0A0
  cmp  r0, r1
  bne  fail
  ldr  r0, [sp, #12]
  ldr  r1, =0xA3A3A3A3
  cmp  r0, r1
  bne  fail
  ldr  r0, =0x2BAD
  mov  r9, r0
  movs r0, #0
  movs r3, #0
  bx   lr

  .ltorg
