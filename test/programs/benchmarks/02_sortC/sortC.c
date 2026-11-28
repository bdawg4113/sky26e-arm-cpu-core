// A benchmark: insertion sort of 32 words, in C. The array starts in
// .data (startup.s copies it to SRAM), in a scrambled order; the program
// sorts it, checks it's in order and holds what it did, and stores the
// pass word, 0x600D600D, at 0x20000000 (0xBAD0BAD0 if not).

#include <stdint.h>

#define RESULT (*(volatile uint32_t *)0x20000000)

#define N 32

static uint32_t a[N] = {
    0x5a17, 0x0031, 0x7fff, 0x1203, 0x4444, 0x0000, 0x6b2c, 0x2e91,
    0x3c0d, 0x7001, 0x0a5a, 0x5a17, 0x1fff, 0x6000, 0x0102, 0x4f4f,
    0x2222, 0x7abc, 0x0e0e, 0x3333, 0x5101, 0x0777, 0x6dde, 0x1a1a,
    0x4000, 0x2b2b, 0x7777, 0x0303, 0x3f00, 0x6666, 0x0010, 0x1111,
};

static void sort(uint32_t *v, int n)
{
    for (int i = 1; i < n; i++) {
        uint32_t x = v[i];
        int j = i - 1;
        while (j >= 0 && v[j] > x) {
            v[j + 1] = v[j];
            j--;
        }
        v[j + 1] = x;
    }
}

int main(void)
{
    uint32_t sum = 0;
    for (int i = 0; i < N; i++) {
        sum += a[i];
    }
    sort(a, N);
    int ok = 1;
    uint32_t after = 0;
    for (int i = 0; i < N; i++) {
        after += a[i];
        if (i > 0 && a[i - 1] > a[i]) {
            ok = 0;
        }
    }
    if (after != sum || a[0] != 0x0000 || a[N - 1] != 0x7fff) {
        ok = 0;
    }
    RESULT = ok ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
