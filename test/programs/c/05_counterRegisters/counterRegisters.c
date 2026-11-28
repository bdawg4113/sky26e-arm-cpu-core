// The cycle counter's register map, at 0x40002000:
//   +0x0  COUNT  read-only: cycles since reset or the last clear
//   +0x4  CLEAR  write any value to clear COUNT; reads 0
//   +0x8  COMPARE, +0xc STATUS (WK8: the compare interrupt; not checked here)
//   every other offset in its 4 KB reads 0 and ignores writes
//
// Checks the reads of CLEAR and an unused offset, that writes to COUNT
// and to an unused offset change nothing, and that CLEAR clears whatever
// value is written to it.
//
// Each check stores one word to SRAM: 1 if it passed, 0 if it failed.
//   0x20000000: CLEAR reads 0
//   0x20000004: offset +0x10 reads 0
//   0x20000008: offset +0xffc (the last word) reads 0
//   0x2000000c: after writing 0x12345678 to COUNT, COUNT is still small
//               (< 256: the write didn't change it)
//   0x20000010: ... and a second read of COUNT is larger (still counting)
//   0x20000014: after writing 0x12345678 to +0x10, +0x10 still reads 0
//   0x20000018: writing 0xffffffff to CLEAR clears COUNT too (< 64)
//
// So when it halts, all seven words are 1.

#define COUNT  (*(volatile unsigned *)0x40002000)
#define CLEAR  (*(volatile unsigned *)0x40002004)
#define UNUSED (*(volatile unsigned *)0x40002010)
#define LAST   (*(volatile unsigned *)0x40002ffc)

#define RESULT ((volatile unsigned *)0x20000000)

void main(void)
{
    CLEAR = 0;

    RESULT[0] = CLEAR == 0;
    RESULT[1] = UNUSED == 0;
    RESULT[2] = LAST == 0;

    COUNT = 0x12345678;
    unsigned first = COUNT;
    unsigned second = COUNT;
    RESULT[3] = first < 256;
    RESULT[4] = second > first;

    UNUSED = 0x12345678;
    RESULT[5] = UNUSED == 0;

    // Let the counter run up first, so a clear that does nothing fails.
    while (COUNT < 200)
        ;
    CLEAR = 0xffffffff;
    RESULT[6] = COUNT < 64;
}
