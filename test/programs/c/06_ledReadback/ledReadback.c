// The LED register (0x40001000) reads back what was written. Bits 5:0
// turn LEDs 5 to 0 on; it's 0 after reset. Reads it once before any
// write, then writes five values and reads each one back.
//
// Each check stores one word to SRAM: 1 if it passed, 0 if it failed.
//   0x20000000: LEDS reads 0 after reset
//   0x20000004: after writing 0x3f (all on), LEDS reads 0x3f
//   0x20000008: after writing 0x15 (alternate LEDs), LEDS reads 0x15
//   0x2000000c: after writing 0x2a (the others), LEDS reads 0x2a
//   0x20000010: after writing 0x01, LEDS reads 0x01
//   0x20000014: after writing 0, LEDS reads 0
//
// So when it halts, all six words are 1.

#define LEDS   (*(volatile unsigned *)0x40001000)

#define RESULT ((volatile unsigned *)0x20000000)

void main(void)
{
    RESULT[0] = LEDS == 0;

    LEDS = 0x3f;
    RESULT[1] = LEDS == 0x3f;
    LEDS = 0x15;
    RESULT[2] = LEDS == 0x15;
    LEDS = 0x2a;
    RESULT[3] = LEDS == 0x2a;
    LEDS = 0x01;
    RESULT[4] = LEDS == 0x01;
    LEDS = 0;
    RESULT[5] = LEDS == 0;
}
