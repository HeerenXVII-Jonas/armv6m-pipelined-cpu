@ MULS under pressure: loads and stores around it, dependent multiplies, and
@ SysTick interrupts (whose handler multiplies too). Checks the final value, and
@ that at least 20 interrupts happened.
  .syntax unified
  .thumb
  ldr  r7, =0x20000000
  movs r0, #0
  str  r0, [r7, #8]        @ interrupt count
  ldr  r1, =0xE000E010
  movs r0, #97             @ reload
  str  r0, [r1, #4]
  str  r0, [r1, #8]
  movs r0, #7
  str  r0, [r1, #0]        @ enable, interrupt, core clock
  movs r2, #1              @ accumulator
  movs r3, #100            @ loop count
loop:
  str  r3, [r7, #12]
  ldr  r4, [r7, #12]
  muls r4, r4, r4          @ load-use
  adds r4, #3
  muls r2, r4, r2          @ dependent
  muls r2, r2, r2
  adds r2, r2, r3
  ldr  r5, [r7, #12]
  nop
  muls r2, r5, r2          @ load in MEM/WB
  adds r2, #1
  str  r2, [r7, #16]
  muls r2, r3, r2          @ store in front
  adds r2, #5
  subs r3, #1
  bne  loop
  movs r0, #0
  str  r0, [r1, #0]
  str  r2, [r7, #0]
  ldr  r0, [r7, #8]
  cmp  r0, #20
  blo  done
  movs r0, #1
  str  r0, [r7, #4]        @ enough interrupts happened
done:
  udf  #0

  .global SysTick_Handler
  .thumb_func
SysTick_Handler:
  ldr  r0, =0x20000008
  ldr  r1, [r0]
  adds r1, #1
  movs r2, #77
  muls r2, r2, r2
  str  r1, [r0]
  bx   lr
