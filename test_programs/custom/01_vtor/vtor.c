// Comprehensive VTOR (0xE000_ED08) architectural verification:
//   1. Reset value == 0 (including across warm resets via +RUNS=2)
//   2. Full 25-bit TBLOFF ([31:7]) R/W & RES0 ([6:0]) masking
//   3. Dynamic vector table relocation across multiple SRAM tables & Code table
//   4. Relocated dispatch for SVCall (#11), HardFault (#3), PendSV (#14), SysTick (#15), IRQ1 (#17)
//   5. Unaligned access to VTOR faults via relocated HardFault without corrupting VTOR

#include <stdint.h>

#define SCB_ICSR        (*(volatile uint32_t *)0xE000ED04u)
#define SCB_VTOR        (*(volatile uint32_t *)0xE000ED08u)
#define RESULT_WORD     (*(volatile uint32_t *)0x20000000u)
#define FAIL_DETAIL     (*(volatile uint32_t *)0x20000004u)

#define COUNTER_CLEAR   (*(volatile uint32_t *)0x40002004u)
#define COUNTER_COMPARE (*(volatile uint32_t *)0x40002008u)
#define COUNTER_STATUS  (*(volatile uint32_t *)0x4000200Cu)

#define ICSR_PENDSVSET  (1u << 28)
#define ICSR_PENDSTSET  (1u << 26)

extern uint32_t __stack_top;
extern void Default_Handler(void);

static volatile uint32_t trace_log;
volatile uint32_t hf_count;

static void fail(uint32_t code, uint32_t detail) {
    FAIL_DETAIL = detail;
    RESULT_WORD = 0xBAD00000u | code;
    __asm__ volatile("udf #0");
    while (1) {}
}

// Baseline SVC_Handler (used when VTOR == 0, linked by startup/vectors.s)
void SVC_Handler(void) {
    trace_log = trace_log * 131u + 0x10u;
}

// Table A handlers (SRAM table A)
static void svc_handler_a(void) {
    trace_log = trace_log * 131u + 0xA1u;
}

static void pendsv_handler_a(void) {
    trace_log = trace_log * 131u + 0xA2u;
}

static void systick_handler_a(void) {
    trace_log = trace_log * 131u + 0xA3u;
}

static void irq1_handler_a(void) {
    COUNTER_STATUS = 2u; // disable & clear compare match
    trace_log = trace_log * 131u + 0xA4u;
}

// Relocated HardFault handler in Table A: advances stacked PC by +2 bytes (16-bit faulting STR/LDR)
__attribute__((naked)) static void hardfault_handler_a(void) {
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

// Table B handlers (second SRAM table at a different 128-byte aligned address)
static void svc_handler_b(void) {
    trace_log = trace_log * 131u + 0xB1u;
}

static void pendsv_handler_b(void) {
    trace_log = trace_log * 131u + 0xB2u;
}

// Table C handlers (relocated read-only vector table in Code / .rodata)
static void svc_handler_c(void) {
    trace_log = trace_log * 131u + 0xC1u;
}

static void pendsv_handler_c(void) {
    trace_log = trace_log * 131u + 0xC2u;
}

__attribute__((aligned(128))) static uint32_t vtable_sram_a[32];
__attribute__((aligned(128))) static uint32_t vtable_sram_b[32];

__attribute__((aligned(128))) static const uint32_t vtable_code_c[32] = {
    [0]  = 0x20004000u,
    [1]  = (uint32_t)&Default_Handler,
    [3]  = (uint32_t)&hardfault_handler_a,
    [11] = (uint32_t)&svc_handler_c,
    [14] = (uint32_t)&pendsv_handler_c,
    [15] = (uint32_t)&Default_Handler,
    [16] = (uint32_t)&Default_Handler,
    [17] = (uint32_t)&Default_Handler,
    [18] = (uint32_t)&Default_Handler,
};

int main(void) {
    trace_log = 0;
    hf_count  = 0;

    // 1. Check VTOR reset value == 0
    uint32_t v = SCB_VTOR;
    if (v != 0x00000000u) fail(1, v);

    // 2. Check all 25 bits of TBLOFF ([31:7]) are writable and [6:0] are RES0
    SCB_VTOR = 0xFFFFFFFFu;
    v = SCB_VTOR;
    if (v != 0xFFFFFF80u) fail(2, v);

    SCB_VTOR = 0x5555557Fu;
    v = SCB_VTOR;
    if (v != 0x55555500u) fail(3, v);

    SCB_VTOR = 0xAAAAAAFFu;
    v = SCB_VTOR;
    if (v != 0xAAAAAA80u) fail(4, v);

    for (uint32_t bit = 7; bit <= 31; bit++) {
        uint32_t pat = (1u << bit) | 0x7Fu;
        SCB_VTOR = pat;
        v = SCB_VTOR;
        if (v != (1u << bit)) fail(5, v);
    }

    // Restore VTOR = 0 and verify baseline SVC still uses table at 0x0000_0000
    SCB_VTOR = 0x00000000u;
    if (SCB_VTOR != 0u) fail(6, SCB_VTOR);
    __asm__ volatile("svc #0" ::: "memory");
    uint32_t expected = 0x10u;
    if (trace_log != expected) fail(7, trace_log);

    // 3. Populate SRAM vector tables A and B
    for (int i = 0; i < 32; i++) {
        vtable_sram_a[i] = (uint32_t)&Default_Handler;
        vtable_sram_b[i] = (uint32_t)&Default_Handler;
    }
    vtable_sram_a[0]  = (uint32_t)&__stack_top;
    vtable_sram_a[3]  = (uint32_t)&hardfault_handler_a;
    vtable_sram_a[11] = (uint32_t)&svc_handler_a;
    vtable_sram_a[14] = (uint32_t)&pendsv_handler_a;
    vtable_sram_a[15] = (uint32_t)&systick_handler_a;
    vtable_sram_a[17] = (uint32_t)&irq1_handler_a;

    vtable_sram_b[0]  = (uint32_t)&__stack_top;
    vtable_sram_b[3]  = (uint32_t)&hardfault_handler_a;
    vtable_sram_b[11] = (uint32_t)&svc_handler_b;
    vtable_sram_b[14] = (uint32_t)&pendsv_handler_b;

    // 4. Relocate to SRAM Table A and immediately trigger SVC, PendSV, SysTick, IRQ1, and HardFault
    SCB_VTOR = (uint32_t)vtable_sram_a;
    __asm__ volatile("svc #0" ::: "memory");
    expected = expected * 131u + 0xA1u;
    if (trace_log != expected) fail(8, trace_log);

    SCB_ICSR = ICSR_PENDSVSET;
    __asm__ volatile("dsb\nisb" ::: "memory");
    expected = expected * 131u + 0xA2u;
    if (trace_log != expected) fail(9, trace_log);

    SCB_ICSR = ICSR_PENDSTSET;
    __asm__ volatile("dsb\nisb" ::: "memory");
    expected = expected * 131u + 0xA3u;
    if (trace_log != expected) fail(10, trace_log);

    // Trigger external IRQ1 via cycle_counter compare interrupt
    COUNTER_STATUS  = 2u;
    COUNTER_COMPARE = 16u;
    COUNTER_STATUS  = 1u;
    COUNTER_CLEAR   = 1u;
    while (trace_log == expected) {
        __asm__ volatile("nop");
    }
    expected = expected * 131u + 0xA4u;
    if (trace_log != expected) fail(11, trace_log);

    // Unaligned write to VTOR (0xE000_ED09) must fault via relocated HardFault_Handler and NOT alter VTOR
    uint32_t saved_vtor = SCB_VTOR;
    __asm__ volatile(
        "ldr r0, =0xE000ED09\n"
        "movs r1, #0\n"
        "str r1, [r0]\n"   // 16-bit STR T1 -> unaligned HardFault, skipped (+2) by hardfault_handler_a
        ::: "r0", "r1", "memory"
    );
    if (hf_count != 1u) fail(12, hf_count);
    if (SCB_VTOR != saved_vtor) fail(13, SCB_VTOR);

    // 5. Switch dynamically to SRAM Table B
    SCB_VTOR = (uint32_t)vtable_sram_b;
    __asm__ volatile("svc #0" ::: "memory");
    expected = expected * 131u + 0xB1u;
    if (trace_log != expected) fail(14, trace_log);

    SCB_ICSR = ICSR_PENDSVSET;
    __asm__ volatile("dsb\nisb" ::: "memory");
    expected = expected * 131u + 0xB2u;
    if (trace_log != expected) fail(15, trace_log);

    // 6. Switch dynamically to Code (.rodata) Table C, and leave VTOR non-zero at halt
    //    so `just test-program-restart custom/01_vtor` verifies reset clears VTOR to 0!
    SCB_VTOR = (uint32_t)vtable_code_c;
    if (SCB_VTOR != (uint32_t)vtable_code_c) fail(16, SCB_VTOR);

    __asm__ volatile("svc #0" ::: "memory");
    expected = expected * 131u + 0xC1u;
    if (trace_log != expected) fail(17, trace_log);

    SCB_ICSR = ICSR_PENDSVSET;
    __asm__ volatile("dsb\nisb" ::: "memory");
    expected = expected * 131u + 0xC2u;
    if (trace_log != expected) fail(18, trace_log);

    RESULT_WORD = 0x600D600Du;
    return 0;
}
