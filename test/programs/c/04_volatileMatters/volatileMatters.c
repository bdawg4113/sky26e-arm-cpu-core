// What `volatile` does, timed. Runs the same loop (add 0 + 1 + ... + 99)
// twice: once on an ordinary variable, and once on a word of SRAM
// (0x20000100) through a volatile pointer, timing each with COUNT
// (0x40002000).
//
// The compiler knows the ordinary loop's answer (4950) without running
// it, so it doesn't: that "loop" takes no time at all. The volatile one
// must load and store the SRAM word every iteration, as written, so it
// takes at least 100 cycles.
//
// Each check stores one word to SRAM: 1 if it passed, 0 if it failed.
//   0x20000000: the ordinary loop's sum is 4950
//   0x20000004: ... and it took less than 64 cycles (it was optimized away)
//   0x20000008: the volatile loop's sum is 4950
//   0x2000000c: ... and it took at least 100 cycles
//
// When it halts, those four words are 1, and the volatile sum is left in
// SRAM: 0x20000100 holds 4950 (0x00001356).

#define COUNT  (*(volatile unsigned *)0x40002000)
#define CLEAR  (*(volatile unsigned *)0x40002004)

#define RESULT ((volatile unsigned *)0x20000000)
#define SUM    (*(volatile unsigned *)0x20000100)

void main(void)
{
    CLEAR = 0;

    unsigned start = COUNT;
    unsigned sum = 0;
    for (unsigned i = 0; i < 100; i++)
        sum += i;
    unsigned plain_time = COUNT - start;

    // The volatile sum lives in SRAM rather than a register, at a fixed
    // address (a volatile local variable would be on the stack).
    start = COUNT;
    SUM = 0;
    for (unsigned i = 0; i < 100; i++)
        SUM += i;
    unsigned volatile_time = COUNT - start;

    RESULT[0] = sum == 4950;
    RESULT[1] = plain_time < 64;
    RESULT[2] = SUM == 4950;
    RESULT[3] = volatile_time >= 100;
}
