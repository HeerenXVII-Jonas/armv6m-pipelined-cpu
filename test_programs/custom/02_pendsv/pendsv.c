// Comprehensive PendSV (#14) and ARMv6-M ICSR (0xE000_ED04) verification:
//   1. Idle ICSR read == 0, NMIPENDSET (bit 31) RAZ/WI ("There is no NMI"), reserved bits RAZ/WI
//   2. PENDSVSET (bit 28) / PENDSVCLR (bit 27, WO) / VECTPENDING ([20:12]) ignoring PRIMASK
//   3. PENDSTSET (bit 26) / PENDSTCLR (bit 25, WO) & ISRPENDING (bit 22, external NVIC IRQs only)
//   4. Tie-breaking priority order at equal priority 0: PendSV (14) -> SysTick (15) -> IRQ1 (17)
//   5. VECTACTIVE ([8:0]) & auto-clear of pending bit on handler entry
//   6. Deferred PendSV from inside SVC_Handler (no same-priority preemption)
//   7. Self-re-pending PendSV from inside PendSV_Handler (no recursive preemption; re-enters on exit)
//   8. Sub-word (STRB) and unaligned access to ICSR trigger HardFault without modifying ICSR

#include <stdint.h>

#define SCB_ICSR        (*(volatile uint32_t *)0xE000ED04u)
#define SCB_VTOR        (*(volatile uint32_t *)0xE000ED08u)
#define RESULT_WORD     (*(volatile uint32_t *)0x20000000u)
#define FAIL_DETAIL     (*(volatile uint32_t *)0x20000004u)

#define COUNTER_CLEAR   (*(volatile uint32_t *)0x40002004u)
#define COUNTER_COMPARE (*(volatile uint32_t *)0x40002008u)
#define COUNTER_STATUS  (*(volatile uint32_t *)0x4000200Cu)

#define ICSR_NMIPENDSET (1u << 31)
#define ICSR_PENDSVSET  (1u << 28)
#define ICSR_PENDSVCLR  (1u << 27)
#define ICSR_PENDSTSET  (1u << 26)
#define ICSR_PENDSTCLR  (1u << 25)
#define ICSR_ISRPENDING (1u << 22)

#define VECTPENDING(x)  (((x) >> 12) & 0x1FFu)
#define VECTACTIVE(x)   ((x) & 0x1FFu)

extern uint32_t __stack_top;
extern void Default_Handler(void);

static volatile uint32_t phase;
static volatile uint32_t order_log;
static volatile uint32_t pendsv_runs;
static volatile uint32_t svc_done;
volatile uint32_t hf_count;

static void fail(uint32_t code, uint32_t detail) {
    FAIL_DETAIL = detail;
    RESULT_WORD = 0xBAD00000u | code;
    __asm__ volatile("udf #0");
    while (1) {}
}

static inline uint32_t read_ipsr(void) {
    uint32_t v;
    __asm__ volatile("mrs %0, ipsr" : "=r"(v));
    return v;
}

__attribute__((naked)) static void my_hardfault_handler(void) {
    __asm__ volatile(
        ".syntax unified\n"
        "mrs r0, msp\n"
        "ldr r1, [r0, #24]\n"
        "adds r1, r1, #2\n"
        "str r1, [r0, #24]\n"
        "ldr r2, =hf_count\n"
        "ldr r3, [r2]\n"
        "adds r3, r3, #1\n"
        "str r3, [r2]\n"
        "bx lr\n"
    );
}

static void my_svc_handler(void) {
    uint32_t icsr = SCB_ICSR;
    if (VECTACTIVE(icsr) != 11u) fail(0x40, icsr);
    if (read_ipsr() != 11u) fail(0x41, read_ipsr());

    // Pend PendSV from inside SVC_Handler: must NOT preempt SVC_Handler!
    SCB_ICSR = ICSR_PENDSVSET;
    __asm__ volatile("dsb\nisb" ::: "memory");

    // If PendSV wrongly preempted SVC_Handler, pendsv_runs would increment before svc_done!
    if (pendsv_runs != 1u) fail(0x42, pendsv_runs);

    icsr = SCB_ICSR;
    if (!(icsr & ICSR_PENDSVSET)) fail(0x43, icsr);
    if (VECTPENDING(icsr) != 14u) fail(0x44, icsr);
    if (VECTACTIVE(icsr) != 11u)  fail(0x45, icsr);
    if (icsr & ICSR_ISRPENDING)   fail(0x46, icsr);

    svc_done = 1u;
    order_log = order_log * 16u + 0xAu;
}

static void my_pendsv_handler(void) {
    uint32_t icsr = SCB_ICSR;
    if (VECTACTIVE(icsr) != 14u) fail(0x20, icsr);
    if (read_ipsr() != 14u) fail(0x21, read_ipsr());
    // Pending bit must be automatically cleared upon entering PendSV_Handler
    if (icsr & ICSR_PENDSVSET) fail(0x22, icsr);

    if (phase == 1u) {
        // Phase 1: SysTick (#15) and IRQ1 (#17) are still pending behind PendSV (#14)
        if (!(icsr & ICSR_PENDSTSET))  fail(0x23, icsr);
        if (!(icsr & ICSR_ISRPENDING)) fail(0x24, icsr);
        if (VECTPENDING(icsr) != 15u)  fail(0x25, icsr);
        order_log = order_log * 16u + 1u;
        pendsv_runs++;
    } else if (phase == 2u) {
        // Phase 2: Deferred PendSV after SVC_Handler returned
        if (svc_done != 1u) fail(0x26, svc_done);
        order_log = order_log * 16u + 0xBu;
        pendsv_runs++;
    } else if (phase == 3u) {
        // Phase 3: Self-re-pending test! First invocation pends itself again.
        pendsv_runs++;
        order_log = order_log * 16u + 0xCu;
        if (pendsv_runs == 3u) {
            SCB_ICSR = ICSR_PENDSVSET;
            __asm__ volatile("dsb\nisb" ::: "memory");
            // Must NOT recursively preempt itself; must still be pending for exit
            uint32_t after = SCB_ICSR;
            if (pendsv_runs != 3u) fail(0x27, pendsv_runs);
            if (!(after & ICSR_PENDSVSET)) fail(0x28, after);
            if (VECTPENDING(after) != 14u) fail(0x29, after);
            if (VECTACTIVE(after) != 14u)  fail(0x2A, after);
        }
    }
}

static void my_systick_handler(void) {
    uint32_t icsr = SCB_ICSR;
    if (VECTACTIVE(icsr) != 15u)  fail(0x30, icsr);
    if (icsr & ICSR_PENDSTSET)    fail(0x31, icsr);
    if (!(icsr & ICSR_ISRPENDING)) fail(0x32, icsr);
    if (VECTPENDING(icsr) != 17u) fail(0x33, icsr);
    order_log = order_log * 16u + 2u;
}

static void my_irq1_handler(void) {
    uint32_t icsr = SCB_ICSR;
    if (VECTACTIVE(icsr) != 17u) fail(0x38, icsr);
    COUNTER_STATUS = 2u; // clear IRQ1 source
    __asm__ volatile("dsb" ::: "memory");
    icsr = SCB_ICSR;
    if (icsr & ICSR_ISRPENDING)  fail(0x39, icsr);
    if (VECTPENDING(icsr) != 0u) fail(0x3A, icsr);
    order_log = order_log * 16u + 3u;
}

__attribute__((aligned(128))) static uint32_t vtable[32];

int main(void) {
    phase       = 0;
    order_log   = 0;
    pendsv_runs = 0;
    svc_done    = 0;
    hf_count    = 0;

    for (int i = 0; i < 32; i++) vtable[i] = (uint32_t)&Default_Handler;
    vtable[0]  = (uint32_t)&__stack_top;
    vtable[3]  = (uint32_t)&my_hardfault_handler;
    vtable[11] = (uint32_t)&my_svc_handler;
    vtable[14] = (uint32_t)&my_pendsv_handler;
    vtable[15] = (uint32_t)&my_systick_handler;
    vtable[17] = (uint32_t)&my_irq1_handler;

    SCB_VTOR = (uint32_t)vtable;

    // 1. Idle ICSR read == 0
    uint32_t icsr = SCB_ICSR;
    if (icsr != 0x00000000u) fail(1, icsr);

    // 2. NMIPENDSET (bit 31) and reserved bits are RAZ/WI (no NMI on this core)
    SCB_ICSR = ICSR_NMIPENDSET | 0x61FFFFFFu;
    __asm__ volatile("dsb\nisb" ::: "memory");
    icsr = SCB_ICSR;
    if (icsr != 0x00000000u) fail(2, icsr);

    // 3. Mask configurable interrupts with PRIMASK = 1 and test PENDSVSET / PENDSVCLR / VECTPENDING
    __asm__ volatile("cpsid i" ::: "memory");
    SCB_ICSR = ICSR_PENDSVSET;
    icsr = SCB_ICSR;
    // Expected: bit 28 (PENDSVSET)=1, bit 27 (PENDSVCLR)=0, bit 22 (ISRPENDING)=0, VECTPENDING=14, VECTACTIVE=0
    if (icsr != (ICSR_PENDSVSET | (14u << 12))) fail(3, icsr);

    // Writing 0 to ICSR must not clear PENDSVSET
    SCB_ICSR = 0u;
    icsr = SCB_ICSR;
    if (icsr != (ICSR_PENDSVSET | (14u << 12))) fail(4, icsr);

    // Writing PENDSVCLR clears pending state
    SCB_ICSR = ICSR_PENDSVCLR;
    icsr = SCB_ICSR;
    if (icsr != 0x00000000u) fail(5, icsr);

    // Unmasking now must NOT enter PendSV since it was cleared
    __asm__ volatile("cpsie i\ndsb\nisb" ::: "memory");
    if (pendsv_runs != 0u) fail(6, pendsv_runs);

    // 4. Test ISRPENDING + PENDSTSET/CLR + PENDSVSET tie-breaking under PRIMASK = 1
    __asm__ volatile("cpsid i" ::: "memory");
    phase = 1u;

    // Fire external IRQ1 (#17) from cycle_counter
    COUNTER_STATUS  = 2u;
    COUNTER_COMPARE = 16u;
    COUNTER_STATUS  = 1u;
    COUNTER_CLEAR   = 1u;
    for (int k = 0; k < 32; k++) __asm__ volatile("nop");

    icsr = SCB_ICSR;
    if (icsr != (ICSR_ISRPENDING | (17u << 12))) fail(7, icsr);

    // Add SysTick (#15) via PENDSTSET -> VECTPENDING must move from 17 to 15
    SCB_ICSR = ICSR_PENDSTSET;
    icsr = SCB_ICSR;
    if (icsr != (ICSR_PENDSTSET | ICSR_ISRPENDING | (15u << 12))) fail(8, icsr);

    // Clear SysTick via PENDSTCLR -> VECTPENDING must return to 17
    SCB_ICSR = ICSR_PENDSTCLR;
    icsr = SCB_ICSR;
    if (icsr != (ICSR_ISRPENDING | (17u << 12))) fail(9, icsr);

    // Re-set SysTick (#15), then set PendSV (#14) -> VECTPENDING must become 14
    SCB_ICSR = ICSR_PENDSTSET;
    SCB_ICSR = ICSR_PENDSVSET;
    icsr = SCB_ICSR;
    if (icsr != (ICSR_PENDSVSET | ICSR_PENDSTSET | ICSR_ISRPENDING | (14u << 12))) fail(10, icsr);

    // Unmask: handlers MUST execute in exact order PendSV (1) -> SysTick (2) -> IRQ1 (3)
    __asm__ volatile("cpsie i\ndsb\nisb" ::: "memory");
    if (order_log != 0x123u) fail(11, order_log);
    if (SCB_ICSR != 0x00000000u) fail(12, SCB_ICSR);

    // 5. Deferred PendSV pended inside SVC_Handler
    phase = 2u;
    order_log = 0;
    __asm__ volatile("svc #0" ::: "memory");
    __asm__ volatile("dsb\nisb" ::: "memory");
    if (order_log != 0xABu) fail(13, order_log);
    if (pendsv_runs != 2u)  fail(14, pendsv_runs);

    // 6. Self-re-pending inside PendSV_Handler
    phase = 3u;
    order_log = 0;
    SCB_ICSR = ICSR_PENDSVSET;
    __asm__ volatile("dsb\nisb" ::: "memory");
    if (pendsv_runs != 4u)  fail(15, pendsv_runs);
    if (order_log != 0xCCu) fail(16, order_log);
    if (SCB_ICSR != 0u)     fail(17, SCB_ICSR);

    // 7. Sub-word (STRB) and unaligned (STR at +1) accesses to ICSR must fault and NOT set PENDSVSET
    __asm__ volatile(
        ".syntax unified\n"
        "ldr r0, =0xE000ED04\n"
        "movs r1, #0xFF\n"
        "strb r1, [r0, #3]\n" // byte write to byte 3 (where bit 28 lives) -> HardFault!
        "adds r0, r0, #1\n"
        "str r1, [r0]\n"      // unaligned word write -> HardFault!
        ::: "r0", "r1", "memory"
    );
    if (hf_count != 2u) fail(18, hf_count);
    if (SCB_ICSR != 0u) fail(19, SCB_ICSR);

    RESULT_WORD = 0x600D600Du;
    return 0;
}
