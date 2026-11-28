// The SysTick interrupt: with TICKINT set, SysTick reaching 0 takes the
// SysTick exception (15). The handler is a C function, SysTick_Handler
// (the vector table names it: startup/vectors.s).
//
// Each check sets one bit of the result word at 0x20000000 if it passes:
//   bit 0: with TICKINT clear, no interrupt (COUNTFLAG still goes to 1)
//   bit 1: with TICKINT set, the handler runs, again and again (main
//          waits, in a loop, until it has run 5 times)
//   bit 2: the handler runs in Handler mode, as exception 15 (it saves
//          the IPSR it reads)
//   bit 3: main's registers and flags are the same after the interrupts
//          (a value kept in a register across the waiting loop, and a
//          comparison made before it, tested after)
//   bit 4: with PRIMASK set (CPSID I), no interrupt; CPSIE I, and the
//          one that was waiting is taken
//   bit 5: once SysTick is disabled, no more
//
// So when it halts, the word is 0x3f.

#include <stdint.h>

#define SYST_CSR (*(volatile uint32_t *)0xE000E010)
#define SYST_RVR (*(volatile uint32_t *)0xE000E014)
#define SYST_CVR (*(volatile uint32_t *)0xE000E018)

#define RESULT   (*(volatile uint32_t *)0x20000000)

#define ENABLE    (1u << 0)
#define TICKINT   (1u << 1)
#define COUNTFLAG (1u << 16)

static volatile uint32_t ticks;
static volatile uint32_t ipsr_seen;

void SysTick_Handler(void)
{
    uint32_t ipsr;
    __asm volatile ("mrs %0, ipsr" : "=r" (ipsr));
    ipsr_seen = ipsr;
    ticks = ticks + 1;
}

// Wait (a spin loop) until `ticks` reaches `n`, or `tries` loops pass.
static int wait_for_ticks(uint32_t n, int tries)
{
    for (int i = 0; i < tries; i++) {
        if (ticks >= n) {
            return 1;
        }
    }
    return 0;
}

int main(void)
{
    uint32_t result = 0;

    // 0. With TICKINT clear: COUNTFLAG, but no interrupt.
    SYST_CSR = 0;
    SYST_RVR = 99;
    SYST_CVR = 0;
    SYST_CSR = ENABLE;
    int flagged = 0;
    for (int i = 0; i < 200 && !flagged; i++) {
        flagged = (SYST_CSR & COUNTFLAG) != 0;
    }
    if (flagged && ticks == 0) {
        result |= 1 << 0;
    }

    // 1-3. TICKINT set: a tick every 100 cycles.
    volatile uint32_t keep = 0x1234;
    uint32_t kept = keep;  // in a register, across the loop
    int before = (kept > 0x1000);
    SYST_CSR = ENABLE | TICKINT;
    if (wait_for_ticks(5, 2000)) {
        result |= 1 << 1;
    }
    if (ipsr_seen == 15) {
        result |= 1 << 2;
    }
    if (kept == 0x1234 && before) {
        result |= 1 << 3;
    }

    // 4. PRIMASK set: SysTick still counts, but waits to be taken.
    __asm volatile ("cpsid i" ::: "memory");
    uint32_t at = ticks;
    int masked = 1;
    for (int i = 0; i < 100; i++) {  // well over 100 cycles: a tick comes
        if (ticks != at) {
            masked = 0;
        }
    }
    __asm volatile ("cpsie i\n\tisb" ::: "memory");
    if (masked && wait_for_ticks(at + 1, 100)) {
        result |= 1 << 4;
    }

    // 5. Disabled: no more. (A tick that came just before is taken
    // first: wait a little before looking.)
    SYST_CSR = 0;
    for (volatile int i = 0; i < 10; i++) {
    }
    at = ticks;
    int quiet = 1;
    for (int i = 0; i < 100; i++) {
        if (ticks != at) {
            quiet = 0;
        }
    }
    if (quiet) {
        result |= 1 << 5;
    }

    RESULT = result;
    return 0;
}
