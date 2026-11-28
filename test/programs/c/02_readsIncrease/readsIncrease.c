// Back-to-back reads of the cycle counter. Clears the counter, then reads
// COUNT (0x40002000) six times in a row. The counter goes up by one every
// cycle, and every read takes at least a cycle, so each read must be
// larger than the one before it. They can't be far apart either: nothing
// runs between the reads but the loads themselves.
//
// Each check stores one word to SRAM: 1 if it passed, 0 if it failed.
//   0x20000000 to 0x20000010: read i+1 is larger than read i (i = 0 to 4)
//   0x20000014: the last read is less than 64 * 6 cycles after the first
//
// So when it halts, all six words are 1.

#define COUNT  (*(volatile unsigned *)0x40002000)
#define CLEAR  (*(volatile unsigned *)0x40002004)

#define RESULT ((volatile unsigned *)0x20000000)

void main(void)
{
    CLEAR = 0;

    // Six reads, in this order: `volatile` keeps the compiler from merging
    // them into one, or reordering them.
    unsigned t0 = COUNT;
    unsigned t1 = COUNT;
    unsigned t2 = COUNT;
    unsigned t3 = COUNT;
    unsigned t4 = COUNT;
    unsigned t5 = COUNT;

    RESULT[0] = t1 > t0;
    RESULT[1] = t2 > t1;
    RESULT[2] = t3 > t2;
    RESULT[3] = t4 > t3;
    RESULT[4] = t5 > t4;
    RESULT[5] = t5 - t0 < 64 * 6;
}
