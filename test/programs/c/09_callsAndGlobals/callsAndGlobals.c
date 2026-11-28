// C with a stack: calls that save registers, recursion, global variables,
// struct copies, and the library code gcc calls on its own.
//
// Each check sets one bit of the result word at 0x20000000 if it passes:
//   bit 0: an initialized global has its initial value (startup.s copied
//          .data), and a zeroed one is 0 (startup.s zeroed .bss)
//   bit 1: recursion: fib(10) = 55, many calls deep
//   bit 2: a function with more arguments than registers (the fifth and
//          sixth go on the stack)
//   bit 3: values that live across calls (in r4-r7, which the callee
//          saves and restores)
//   bit 4: copying a big struct (gcc calls memcpy) and zeroing an array
//          (memset)
//   bit 5: unsigned division and remainder (gcc calls libgcc's
//          __aeabi_uidivmod: the core has no divide instruction)
//
// So when it halts, the word is 0x3f.

#include <stdint.h>

#define RESULT (*(volatile uint32_t *)0x20000000)

int counter = 7;          // .data
int zeroed;               // .bss

struct big {
    int words[12];
};

// noinline keeps them real calls, so the stack is used.
__attribute__((noinline)) static int fib(int n)
{
    return n < 2 ? n : fib(n - 1) + fib(n - 2);
}

__attribute__((noinline)) static int six(int a, int b, int c, int d, int e, int f)
{
    return a + b + c + d + e + f;  // (no multiplies: MULS isn't in the core yet)
}

__attribute__((noinline)) static int bump(int x)
{
    counter += x;
    return counter;
}

__attribute__((noinline)) static void fill(struct big *b, int start)
{
    for (int i = 0; i < 12; i++) {
        b->words[i] = start + i;
    }
}

__attribute__((noinline)) static int sum(const int *a, int n)
{
    int total = 0;
    for (int i = 0; i < n; i++) {
        total += a[i];
    }
    return total;
}

volatile unsigned dividend = 1000003, divisor = 97;
volatile int one = 1;  // volatile: gcc can't work out six()'s answer itself

int main(void)
{
    uint32_t result = 0;

    if (counter == 7 && zeroed == 0) {
        result |= 1u << 0;
    }

    if (fib(10) == 55) {
        result |= 1u << 1;
    }

    int k = one;
    if (six(k, k + 1, k + 2, k + 3, k + 4, k + 5) == 21) {
        result |= 1u << 2;
    }

    // a, b and c are needed after each call, so they stay in registers the
    // callee must save.
    int a = bump(1);     // 8
    int b = bump(2);     // 10
    int c = bump(3);     // 13
    if (a == 8 && b == 10 && c == 13 && bump(0) == 13) {
        result |= 1u << 3;
    }

    struct big x, y;
    fill(&x, 100);
    y = x;                       // memcpy
    int zeros[16] = {0};         // memset
    if (sum(y.words, 12) == 12 * 100 + 66 && sum(zeros, 16) == 0) {
        result |= 1u << 4;
    }

    unsigned q = dividend / divisor, r = dividend % divisor;
    if (q == 10309 && r == 30) {
        result |= 1u << 5;
    }

    RESULT = result;
    return 0;
}
