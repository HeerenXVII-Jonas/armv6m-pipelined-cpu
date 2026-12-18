// Preemptive Two-Thread RTOS Context Switcher on ARMv6-M using VTOR + SysTick + PendSV + PSP:
//   - Relocates the OS vector table to SRAM via VTOR (simulating bootloader -> RTOS handoff).
//   - Initializes two independent user threads (Thread 0 and Thread 1), each with its own
//     Process Stack (PSP) and callee-saved register state (r4-r7), running in Thread mode
//     on PSP (CONTROL.SPSEL = 1), while the kernel handlers run on MSP.
//   - SysTick fires periodically as the RTOS tick and pends PendSV via ICSR.PENDSVSET.
//   - PendSV_Handler performs a full ARMv6-M context switch (saving r4-r7 to current PSP,
//     switching active TCB, restoring r4-r7 from next PSP, and returning via EXC_RETURN = 0xFFFFFFFD).
//   - Both threads compute distinct accumulators across multiple preemptive context switches;
//     once both threads complete their work, Thread 0 verifies all invariants and writes 0x600D600D.

#include <stdint.h>

#define SCB_ICSR        (*(volatile uint32_t *)0xE000ED04u)
#define SCB_VTOR        (*(volatile uint32_t *)0xE000ED08u)
#define SYST_CSR        (*(volatile uint32_t *)0xE000E010u)
#define SYST_RVR        (*(volatile uint32_t *)0xE000E014u)
#define SYST_CVR        (*(volatile uint32_t *)0xE000E018u)

#define RESULT_WORD     (*(volatile uint32_t *)0x20000000u)
#define SWITCH_COUNT_W  (*(volatile uint32_t *)0x20000004u)

#define ICSR_PENDSVSET  (1u << 28)

extern uint32_t __stack_top;
extern void Default_Handler(void);

__attribute__((aligned(8))) static uint32_t stack_t0[128];
__attribute__((aligned(8))) static uint32_t stack_t1[128];

volatile uint32_t tcb_psp[2];
volatile uint32_t current_thread;
volatile uint32_t switch_count;
static volatile uint32_t t0_acc;
static volatile uint32_t t1_acc;
static volatile uint32_t t1_done;

static void rt_systick_handler(void) {
    // Periodic OS tick: request deferred context switch via PendSV
    SCB_ICSR = ICSR_PENDSVSET;
}

// Full ARMv6-M FreeRTOS-style PendSV context switch on PSP (saves/restores r4-r11)
__attribute__((naked)) static void rt_pendsv_handler(void) {
    __asm__ volatile(
        ".syntax unified\n"
        // Save outgoing thread's r4-r11 onto its PSP
        "mrs r0, psp\n"
        "subs r0, r0, #32\n"
        "stmia r0!, {r4-r7}\n"
        "mov r4, r8\n"
        "mov r5, r9\n"
        "mov r6, r10\n"
        "mov r7, r11\n"
        "stmia r0!, {r4-r7}\n"
        "subs r0, r0, #32\n"

        // tcb_psp[current_thread] = r0; current_thread ^= 1;
        "ldr r1, =current_thread\n"
        "ldr r2, [r1]\n"
        "ldr r3, =tcb_psp\n"
        "lsls r2, r2, #2\n"
        "str r0, [r3, r2]\n"

        "ldr r2, [r1]\n"
        "movs r0, #1\n"
        "eors r2, r2, r0\n"
        "str r2, [r1]\n"

        // switch_count++
        "ldr r1, =switch_count\n"
        "ldr r0, [r1]\n"
        "adds r0, r0, #1\n"
        "str r0, [r1]\n"

        // Restore incoming thread's r4-r11 from its PSP
        "lsls r2, r2, #2\n"
        "ldr r0, [r3, r2]\n"
        "adds r0, r0, #16\n"
        "ldmia r0!, {r4-r7}\n"
        "mov r8, r4\n"
        "mov r9, r5\n"
        "mov r10, r6\n"
        "mov r11, r7\n"
        "msr psp, r0\n"
        "subs r0, r0, #32\n"
        "ldmia r0!, {r4-r7}\n"

        // Return to Thread mode using PSP (0xFFFFFFFD is already in LR)
        "bx lr\n"
    );
}

static void thread1_entry(void) {
    uint32_t sum = 0;
    for (uint32_t i = 1; i <= 256; i++) {
        sum += (i * 7u) ^ 0x5Au;
        t1_acc = sum;
    }
    t1_done = 1u;
    while (1) {
        // Yield remaining time slices immediately via PendSV
        SCB_ICSR = ICSR_PENDSVSET;
        __asm__ volatile("dsb\nisb" ::: "memory");
    }
}

__attribute__((aligned(128))) static uint32_t os_vtable[32];

int main(void) {
    current_thread = 0;
    switch_count   = 0;
    t0_acc         = 0;
    t1_acc         = 0;
    t1_done        = 0;

    // 1. Relocate vector table to OS table in SRAM via VTOR
    for (int i = 0; i < 32; i++) os_vtable[i] = (uint32_t)&Default_Handler;
    os_vtable[0]  = (uint32_t)&__stack_top;
    os_vtable[14] = (uint32_t)&rt_pendsv_handler;
    os_vtable[15] = (uint32_t)&rt_systick_handler;
    SCB_VTOR = (uint32_t)os_vtable;

    // 2. Build initial stack frame for Thread 1 on stack_t1:
    //    [sw frame: r4, r5, r6, r7] followed by [hw exception frame: r0, r1, r2, r3, r12, lr, pc, xPSR]
    uint32_t *sp1 = &stack_t1[128];
    sp1 -= 8; // hardware frame
    sp1[0] = 0x10101010u;                   // r0
    sp1[1] = 0x11111111u;                   // r1
    sp1[2] = 0x12121212u;                   // r2
    sp1[3] = 0x13131313u;                   // r3
    sp1[4] = 0x1C1C1C1Cu;                   // r12
    sp1[5] = (uint32_t)&Default_Handler;    // lr
    sp1[6] = ((uint32_t)&thread1_entry) & ~1u; // return PC (Thumb state is in xPSR[24])
    sp1[7] = 0x01000000u;                   // xPSR (Thumb bit = 1, IPSR = 0)
    sp1 -= 8; // software-saved r4-r11
    sp1[0] = 0x44444444u;
    sp1[1] = 0x55555555u;
    sp1[2] = 0x66666666u;
    sp1[3] = 0x77777777u;
    sp1[4] = 0x88888888u;
    sp1[5] = 0x99999999u;
    sp1[6] = 0xAAAAAAAAu;
    sp1[7] = 0xBBBBBBBBu;
    tcb_psp[1] = (uint32_t)sp1;

    // 3. Switch Thread 0 (current main) onto stack_t0 via PSP (CONTROL.SPSEL = 1)
    uint32_t psp0 = (uint32_t)&stack_t0[128];
    __asm__ volatile(
        "msr psp, %0\n"
        "movs r0, #2\n"
        "msr control, r0\n"
        "isb\n"
        :
        : "r"(psp0)
        : "r0", "memory"
    );

    // 4. Start periodic SysTick interrupt (every 2000 cycles: > context-switch cost even on qspi + 30% waits)
    SYST_RVR = 1999u;
    SYST_CVR = 0u;
    SYST_CSR = 0x7u; // ENABLE | TICKINT | CLKSOURCE

    // Thread 0 workload runs concurrently with Thread 1 across preemptive slices
    uint32_t sum0 = 0;
    for (uint32_t i = 1; i <= 256; i++) {
        sum0 += (i * 11u) ^ 0xA5u;
        t0_acc = sum0;
    }

    // Wait until Thread 1 finishes its workload as well
    while (!t1_done) {
        __asm__ volatile("nop");
    }

    // Stop SysTick before checking final results
    SYST_CSR = 0u;
    SCB_ICSR = (1u << 25) | (1u << 27); // clear any trailing pending SysTick / PendSV
    __asm__ volatile("dsb\nisb" ::: "memory");

    // Compute reference sums independently
    uint32_t ref0 = 0, ref1 = 0;
    for (uint32_t i = 1; i <= 256; i++) {
        ref0 += (i * 11u) ^ 0xA5u;
        ref1 += (i * 7u) ^ 0x5Au;
    }

    SWITCH_COUNT_W = switch_count;
    if (t0_acc != ref0 || t1_acc != ref1 || switch_count < 2u) {
        RESULT_WORD = 0xBAD0DEADu;
    } else {
        RESULT_WORD = 0x600D600Du;
    }
    __asm__ volatile("udf #0");
    while (1) {}
}
