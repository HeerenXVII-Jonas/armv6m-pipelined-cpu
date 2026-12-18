@ Feature test: early restart in the data cache.
@ A load that misses is answered as soon as its word arrives in the line
@ fill. This checks the answered word at each offset 0-3 of a line (word
@ loads, and byte/halfword loads, signed and unsigned), the rest of the
@ line after an early answer, misses whose victim is dirty (write-back
@ first, then the fill), a store right after a missing load (same word,
@ same line, other line), LDM, PUSH/POP and exception unstacking on lines
@ that miss. Pass: 0x600D600D at 0x20000000; on a failure 0xBAD0BAD0 there
@ and the number of the failed check at 0x20000004.
@
@ Data cache it targets: 2 sets x 7 ways x 16 B, LRU, write back, write
@ around (a store that misses goes to memory and allocates nothing), so
@ the stores of the set-up loop leave every line out of the cache.

  .syntax unified
  .thumb

  .equ KEY,  0x8F3CA5E1        @ memory word at address a holds a ^ KEY
  .equ AREA, 0x20000200        @ pattern area: 0x20000200 - 0x200009FF

@ r7 counts checks. EXPECT got, want: fail unless got == want.
  .macro EXPECT got, want
  adds r7, #1
  cmp  \got, \want
  beq  1f
  bl   fail                    @ (B<cond> can't reach it)
1:
  .endm

@ a literal pool here, jumped over (LDR literal reaches 1 KiB)
  .macro POOL
  b    1f
  .ltorg
1:
  .endm

@ r6 = (address in \a) ^ KEY, the word memory holds there. KEY stays in r8:
@ a literal load would go through the data cache and move its lines.
  .macro PATTERN a
  mov  r6, r8
  eors r6, \a
  .endm

@ A line that is not in the cache: load word \first first (the miss, answered
@ early), use the value in the next instruction, then the line's four words
@ (hits once the fill is done).
  .macro LINE_TEST base, first
  ldr  r0, =\base
  ldr  r1, [r0, #\first]
  movs r2, r1                  @ uses the early answer at once
  adds r0, #\first
  PATTERN r0
  EXPECT r2, r6
  ldr  r0, =\base
  ldr  r1, [r0, #0]
  PATTERN r0
  EXPECT r1, r6
  adds r0, #4
  ldr  r1, [r0]
  PATTERN r0
  EXPECT r1, r6
  adds r0, #4
  ldr  r1, [r0]
  PATTERN r0
  EXPECT r1, r6
  adds r0, #4
  ldr  r1, [r0]
  PATTERN r0
  EXPECT r1, r6
  .endm

@ Byte load (unsigned) of byte \b of word \w of a line that misses
  .macro LDRB_TEST base, w, b
  ldr  r0, =\base + 4*\w
  ldrb r1, [r0, #\b]
  PATTERN r0
  lsrs r6, r6, #(8*\b)
  uxtb r6, r6
  EXPECT r1, r6
  .endm

@ Signed halfword load of the upper half of word \w of a line that misses
  .macro LDRSH_TEST base, w
  ldr  r0, =\base + 4*\w
  movs r3, #2
  ldrsh r1, [r0, r3]
  PATTERN r0
  asrs r6, r6, #16
  EXPECT r1, r6
  .endm

@ Signed byte load of byte \b of word \w of a line that misses
  .macro LDRSB_TEST base, w, b
  ldr  r0, =\base + 4*\w
  movs r3, #\b
  ldrsb r1, [r0, r3]
  PATTERN r0
  lsls r6, r6, #(24 - 8*\b)
  asrs r6, r6, #24
  EXPECT r1, r6
  .endm

  .global _start
  .thumb_func
_start:
  movs r7, #0
  ldr  r0, =KEY
  mov  r8, r0

  @ ---- set-up: every word of the area holds its address ^ KEY ----
  ldr  r0, =AREA
  ldr  r1, =AREA + 0x800
  ldr  r2, =KEY
init:
  movs r3, r0
  eors r3, r2
  str  r3, [r0]
  adds r0, #4
  cmp  r0, r1
  bne  init
  POOL

  @ ---- A: the word that missed, at each offset; then the rest of its line ----
  LINE_TEST 0x20000200, 0
  LINE_TEST 0x20000210, 4
  LINE_TEST 0x20000220, 8
  LINE_TEST 0x20000230, 12
  POOL

  @ ---- B: byte and halfword loads that miss, at each offset ----
  LDRB_TEST  0x20000240, 0, 0
  LDRB_TEST  0x20000250, 1, 1
  LDRB_TEST  0x20000260, 2, 2
  LDRB_TEST  0x20000270, 3, 3
  LDRSH_TEST 0x20000280, 0
  LDRSH_TEST 0x20000290, 1
  LDRSH_TEST 0x200002A0, 2
  LDRSH_TEST 0x200002B0, 3
  POOL
  LDRSB_TEST 0x200002C0, 0, 3
  LDRSB_TEST 0x200002D0, 1, 2
  LDRSB_TEST 0x200002E0, 2, 1
  LDRSB_TEST 0x200002F0, 3, 0
  POOL

  @ ---- C: misses whose victim is dirty ----
  @ Fill set 0 (address bit 4 = 0) with 7 lines, 0x20000400 + 0x20*i, and
  @ make each dirty: words 0 and 3 become ~(address ^ KEY).
  ldr  r0, =0x20000400
  ldr  r4, =0x200004E0
dirty_fill:
  ldr  r1, [r0, #4]            @ miss: allocates the line
  PATTERN r0
  mvns r6, r6
  str  r6, [r0, #0]            @ hit: dirty
  adds r0, #12
  PATTERN r0
  mvns r6, r6
  str  r6, [r0, #0]
  adds r0, #20
  cmp  r0, r4
  bne  dirty_fill
  @ Four new set-0 lines, missing at word 0, 1, 2, 3: each evicts the oldest
  @ dirty line (written back first, then the fill).
  LINE_TEST 0x200004E0, 0
  LINE_TEST 0x20000500, 4
  LINE_TEST 0x20000520, 8
  LINE_TEST 0x20000540, 12
  POOL
  @ The evicted lines must be in memory, stores included. Each reload
  @ misses (word 3 first, the last beat) and evicts more dirty lines.
  ldr  r0, =0x20000400
  ldr  r4, =0x20000480
dirty_check:
  ldr  r1, [r0, #12]           @ miss
  movs r2, r1
  adds r0, #12
  PATTERN r0
  mvns r6, r6
  EXPECT r2, r6
  subs r0, #12
  ldr  r1, [r0, #0]
  PATTERN r0
  mvns r6, r6
  EXPECT r1, r6
  adds r0, #4
  ldr  r1, [r0, #0]
  PATTERN r0                   @ word 1 was never stored to
  EXPECT r1, r6
  adds r0, #28
  cmp  r0, r4
  bne  dirty_check
  @ ... and the dirty lines evicted by those reloads too
  ldr  r0, =0x20000480
  ldr  r4, =0x200004E0
dirty_check2:
  ldr  r1, [r0, #0]
  PATTERN r0
  mvns r6, r6
  EXPECT r1, r6
  adds r0, #12
  ldr  r1, [r0, #0]
  PATTERN r0
  mvns r6, r6
  EXPECT r1, r6
  adds r0, #20
  cmp  r0, r4
  bne  dirty_check2
  POOL

  @ ---- D: a store right after a load that misses ----
  ldr  r3, =0x13579BDF
  @ D1: store to another word of the line being filled
  ldr  r0, =0x20000600
  ldr  r1, [r0, #4]            @ miss
  str  r3, [r0, #8]            @ must wait for the fill, then hit
  movs r2, r1
  ldr  r5, [r0, #8]
  EXPECT r5, r3
  adds r0, #4
  PATTERN r0
  EXPECT r2, r6
  adds r0, #8
  ldr  r1, [r0]
  PATTERN r0
  EXPECT r1, r6
  @ D2: store to the word just loaded
  ldr  r0, =0x20000610
  ldr  r1, [r0, #0]            @ miss
  str  r3, [r0, #0]
  ldr  r5, [r0, #0]
  EXPECT r5, r3
  PATTERN r0
  EXPECT r1, r6
  @ D3: store to a line not in the cache (goes around to memory)
  ldr  r0, =0x20000620
  ldr  r4, =0x20000700
  ldr  r1, [r0, #12]           @ miss
  str  r3, [r4, #4]
  adds r0, #12
  PATTERN r0
  EXPECT r1, r6
  ldr  r5, [r4, #4]            @ miss: the stored word, from memory
  EXPECT r5, r3
  @ D4: byte store into the word just loaded
  ldr  r0, =0x20000630
  ldr  r1, [r0, #8]            @ miss
  strb r3, [r0, #9]
  ldr  r5, [r0, #8]
  adds r0, #8
  PATTERN r0
  EXPECT r1, r6
  ldr  r2, =0x0000FF00
  bics r6, r2
  ldr  r2, =0x0000DF00         @ low byte of r3, in byte 1
  orrs r6, r2
  EXPECT r5, r6
  @ D5: load that misses, then a load of another line that misses
  ldr  r0, =0x20000640
  ldr  r4, =0x20000750
  ldr  r1, [r0, #4]
  ldr  r2, [r4, #8]
  adds r0, #4
  PATTERN r0
  EXPECT r1, r6
  adds r4, #8
  PATTERN r4
  EXPECT r2, r6

  POOL

  @ ---- E: LDM and PUSH/POP on lines that miss ----
  ldr  r0, =0x20000660
  ldm  r0!, {r1-r4}
  ldr  r0, =0x20000660
  PATTERN r0
  EXPECT r1, r6
  adds r0, #4
  PATTERN r0
  EXPECT r2, r6
  adds r0, #4
  PATTERN r0
  EXPECT r3, r6
  adds r0, #4
  PATTERN r0
  EXPECT r4, r6
  ldr  r0, =0x20000674         @ LDM from word 1 of a line that misses
  ldm  r0!, {r1-r3}
  ldr  r0, =0x20000674
  PATTERN r0
  EXPECT r1, r6
  adds r0, #4
  PATTERN r0
  EXPECT r2, r6
  adds r0, #4
  PATTERN r0
  EXPECT r3, r6
  @ PUSH goes around the cache (the stack lines aren't in it), POP misses
  ldr  r1, =0x11111111
  ldr  r2, =0x22222222
  ldr  r3, =0x33333333
  ldr  r4, =0x44444444
  push {r1-r4}
  movs r1, #0
  movs r2, #0
  movs r3, #0
  movs r4, #0
  pop  {r1-r4}
  ldr  r6, =0x11111111
  EXPECT r1, r6
  ldr  r6, =0x22222222
  EXPECT r2, r6
  ldr  r6, =0x33333333
  EXPECT r3, r6
  ldr  r6, =0x44444444
  EXPECT r4, r6

  POOL

  @ ---- F: exception stacking and unstacking through the cache ----
  @ Part of the frame hits the line POP just filled, part goes around;
  @ unstacking misses. The handler's own load misses too.
  ldr  r0, =0xA0A0A0A0
  ldr  r1, =0xA1A1A1A1
  ldr  r2, =0xA2A2A2A2
  ldr  r3, =0xA3A3A3A3
  ldr  r4, =0x20000680
  mov  r12, r4
  ldr  r5, [r4, #4]            @ miss, right before the SVC
  svc  #0
  ldr  r6, =0xA0A0A0A0
  EXPECT r0, r6
  ldr  r6, =0xA1A1A1A1
  EXPECT r1, r6
  ldr  r6, =0xA2A2A2A2
  EXPECT r2, r6
  ldr  r6, =0xA3A3A3A3
  EXPECT r3, r6
  mov  r6, r12
  EXPECT r4, r6
  adds r4, #4
  PATTERN r4
  EXPECT r5, r6
  ldr  r6, =0x2BAD             @ the handler ran
  mov  r4, r9
  EXPECT r4, r6

  @ ---- pass ----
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
  ldr  r0, =0x200006B8         @ a line that misses, word 2
  ldr  r1, [r0]
  PATTERN r0
  cmp  r1, r6
  bne  fail
  ldr  r0, =0x2BAD
  mov  r9, r0
  movs r0, #0                  @ the caller's r0-r3 and r12 come back
  movs r1, #0                  @ from the frame
  movs r2, #0
  movs r3, #0
  mov  r12, r0
  bx   lr

  .ltorg
