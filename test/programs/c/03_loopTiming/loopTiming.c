// Timing a loop with the cycle counter. Times two loops that write the LED
// register (0x40001000), one 16 times and one 64 times, by reading COUNT
// (0x40002000) before and after each.
//
// Cores differ a lot in how many cycles a loop takes (pipeline depth,
// forwarding, how long a bus access waits), so the bounds are loose. Every
// iteration does at least one store, and a store takes at least a cycle;
// and no correct core takes 40 cycles an iteration.
//
// Each check stores one word to SRAM: 1 if it passed, 0 if it failed.
//   0x20000000: the 16-iteration loop takes at least 16 cycles
//   0x20000004: ... and at most 40 * 16 + 100
//   0x20000008: the 64-iteration loop takes at least 64 cycles
//   0x2000000c: ... and at most 40 * 64 + 100
//   0x20000010: the 64-iteration loop takes longer than the 16-iteration one
//   0x20000014: the LEDs show the last value written (63)
//
// So when it halts, all six words are 1.

#define COUNT  (*(volatile unsigned *)0x40002000)
#define CLEAR  (*(volatile unsigned *)0x40002004)
#define LEDS   (*(volatile unsigned *)0x40001000)

#define RESULT ((volatile unsigned *)0x20000000)

void main(void)
{
    CLEAR = 0;

    // LEDS is volatile, so the compiler must do all 16 stores: it can't
    // drop the loop, or keep only the last value.
    unsigned start = COUNT;
    for (unsigned i = 0; i < 16; i++)
        LEDS = i;
    unsigned short_loop = COUNT - start;

    start = COUNT;
    for (unsigned i = 0; i < 64; i++)
        LEDS = i;
    unsigned long_loop = COUNT - start;

    RESULT[0] = short_loop >= 16;
    RESULT[1] = short_loop <= 40 * 16 + 100;
    RESULT[2] = long_loop >= 64;
    RESULT[3] = long_loop <= 40 * 64 + 100;
    RESULT[4] = long_loop > short_loop;
    RESULT[5] = LEDS == 63;
}
