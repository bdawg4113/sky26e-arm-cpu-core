// A benchmark: deep chains of calls and returns, in C. fib(10) the slow,
// doubly recursive way (177 calls), and a recursive sum of 1 to 40 (40
// calls deep), each checked against the answer. It stores the pass word,
// 0x600D600D, at 0x20000000 (0xBAD0BAD0 if a check fails).

#include <stdint.h>

#define RESULT (*(volatile uint32_t *)0x20000000)

// (noinline and the volatile argument keep the compiler from turning
// these into loops, or working them out itself.)
__attribute__((noinline)) static uint32_t fib(uint32_t n)
{
    return n < 2 ? n : fib(n - 1) + fib(n - 2);
}

__attribute__((noinline)) static uint32_t sum_to(uint32_t n)
{
    if (n == 0) {
        return 0;
    }
    return n + sum_to(n - 1);
}

int main(void)
{
    volatile uint32_t ten = 10;
    volatile uint32_t forty = 40;
    int ok = (fib(ten) == 55) && (sum_to(forty) == 820);
    RESULT = ok ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
