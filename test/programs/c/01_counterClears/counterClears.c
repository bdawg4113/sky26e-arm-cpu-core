// The cycle counter clears and counts. Waits until the counter (COUNT,
// 0x40002000) reaches 200, then writes CLEAR (0x40002004) and reads COUNT
// twice. Also reads CLEAR, which always reads 0.
//
// Each check stores one word to SRAM: 1 if it passed, 0 if it failed.
//   0x20000000: COUNT, read right after the CLEAR write, is small (< 64)
//   0x20000004: a second read of COUNT is larger than the first
//   0x20000008: a read of CLEAR returns 0
//
// So when it halts, all three words are 1.

// Peripheral registers. `volatile` makes the compiler do every access,
// in program order, rather than keeping a value in a register.
#define COUNT  (*(volatile unsigned *)0x40002000)
#define CLEAR  (*(volatile unsigned *)0x40002004)

// Pass/fail results, one word per check.
#define RESULT ((volatile unsigned *)0x20000000)

void main(void)
{
    // Let the counter run up first, so a clear that does nothing fails.
    while (COUNT < 200)
        ;

    CLEAR = 0;
    unsigned first = COUNT;
    unsigned second = COUNT;

    RESULT[0] = first < 64;
    RESULT[1] = second > first;
    RESULT[2] = CLEAR == 0;
}
