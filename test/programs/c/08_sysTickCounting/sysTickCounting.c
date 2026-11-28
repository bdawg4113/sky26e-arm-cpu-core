// SysTick counting: down from RVR, once a cycle, wrapping at 0.
//
// Each check sets one bit of the result word at 0x20000000 if it passes:
//   bit 0: once enabled, CVR counts down (a later read is smaller)
//   bit 1: CVR never reads more than RVR
//   bit 2: COUNTFLAG goes to 1 (within a generous number of polls)
//   bit 3: ... and reading CSR cleared it
//   bit 4: it counts about once a cycle: two reads 100 or so cycles
//          apart (a loop of at least 20 iterations, each at least 5
//          cycles) differ by at least 100 and at most 2000 (CVR wraps
//          every 4096 cycles here)
//   bit 5: COUNTFLAG goes to 1 again: it keeps wrapping
//   bit 6: once disabled, CVR stops
//   bit 7: with RVR 0, the counter stops at 0 after its next wrap
//
// So when it halts, the word is 0xff.

#include <stdint.h>

#define SYST_CSR (*(volatile uint32_t *)0xE000E010)
#define SYST_RVR (*(volatile uint32_t *)0xE000E014)
#define SYST_CVR (*(volatile uint32_t *)0xE000E018)

#define RESULT   (*(volatile uint32_t *)0x20000000)

#define ENABLE    (1u << 0)
#define COUNTFLAG (1u << 16)

// Poll COUNTFLAG up to `tries` times; 1 if it was set.
static int wait_for_flag(int tries)
{
    for (int i = 0; i < tries; i++) {
        if (SYST_CSR & COUNTFLAG) {
            return 1;
        }
    }
    return 0;
}

int main(void)
{
    uint32_t result = 0;

    // A slow wrap first, to see it count: RVR 4095, from 0 (the write to
    // CVR), so the first tick loads 4095.
    SYST_CSR = 0;
    SYST_RVR = 4095;
    SYST_CVR = 0;
    SYST_CSR = ENABLE;
    (void)SYST_CVR;  // may still be 0: the first tick is what loads RVR
    uint32_t a = SYST_CVR;
    uint32_t b = SYST_CVR;
    if (b < a) {
        result |= 1u << 0;
    }
    if (a <= 4095 && b <= 4095) {
        result |= 1u << 1;
    }

    // About 100 cycles of loop, at least.
    uint32_t before = SYST_CVR;
    for (volatile int i = 0; i < 20; i++) {
    }
    uint32_t after = SYST_CVR;
    uint32_t elapsed = (before - after) & 0xFFF;  // the count mod 4096
    if (elapsed >= 100 && elapsed <= 2000) {
        result |= 1u << 4;
    }

    // A fast wrap: RVR 50.
    SYST_RVR = 50;
    SYST_CVR = 0;
    (void)SYST_CSR;  // clear COUNTFLAG
    if (wait_for_flag(200)) {
        result |= 1u << 2;
    }
    if ((SYST_CSR & COUNTFLAG) == 0) {
        result |= 1u << 3;
    }
    if (wait_for_flag(200)) {
        result |= 1u << 5;
    }

    SYST_CSR = 0;
    uint32_t stopped = SYST_CVR;
    for (volatile int i = 0; i < 5; i++) {
    }
    if (SYST_CVR == stopped) {
        result |= 1u << 6;
    }

    // RVR 0: after the next wrap, CVR stays 0.
    SYST_RVR = 0;
    SYST_CSR = ENABLE;
    for (volatile int i = 0; i < 20; i++) {  // more than 51 cycles: it has wrapped
    }
    if (SYST_CVR == 0 && SYST_CVR == 0) {
        result |= 1u << 7;
    }
    SYST_CSR = 0;

    RESULT = result;
    return 0;
}
