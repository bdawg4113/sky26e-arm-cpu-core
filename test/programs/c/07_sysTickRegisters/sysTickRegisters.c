// SysTick's registers, with the counter off: what each holds after a
// write, as the ARM ARM (B3.3) defines it.
//
// Each check sets one bit of the result word at 0x20000000 if it passes:
//   bit 0: RVR reads back the low 24 bits written (RELOAD)
//   bit 1: ... and its top 8 bits read as 0 (they're RAZ/WI)
//   bit 2: a write to CVR clears it to 0, whatever the value written
//   bit 3: CSR reads back ENABLE = 0 and TICKINT as written (1, then 0)
//   bit 4: COUNTFLAG is 0 after a write to CVR
//   bit 5: with the counter off, CVR stays where it is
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

int main(void)
{
    uint32_t result = 0;

    SYST_CSR = 0;
    SYST_RVR = 0xAB123456;
    uint32_t rvr = SYST_RVR;
    if ((rvr & 0x00FFFFFF) == 0x123456) {
        result |= 1u << 0;
    }
    if ((rvr & 0xFF000000) == 0) {
        result |= 1u << 1;
    }

    SYST_CVR = 0x55;
    if (SYST_CVR == 0) {
        result |= 1u << 2;
    }

    SYST_CSR = TICKINT;
    uint32_t with_tickint = SYST_CSR;
    SYST_CSR = 0;
    uint32_t without = SYST_CSR;
    if ((with_tickint & (ENABLE | TICKINT)) == TICKINT && (without & (ENABLE | TICKINT)) == 0) {
        result |= 1u << 3;
    }

    if ((SYST_CSR & COUNTFLAG) == 0) {
        result |= 1u << 4;
    }

    uint32_t first = SYST_CVR;
    for (volatile int i = 0; i < 10; i++) {
    }
    if (SYST_CVR == first) {
        result |= 1u << 5;
    }

    RESULT = result;
    return 0;
}
