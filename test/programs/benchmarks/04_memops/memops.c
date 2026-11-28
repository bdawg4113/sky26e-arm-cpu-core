// A benchmark: copying and filling memory, in C, with the library's
// memcpy and memset (c/lib.c) and a struct copy (which gcc does with
// memcpy). It fills a 64-byte buffer with a pattern, copies it twice
// (at word and byte offsets), zeroes part of it, copies a 32-byte struct
// back and forth, and checks a checksum of everything. It stores the
// pass word, 0x600D600D, at 0x20000000 (0xBAD0BAD0 if a check fails).

#include <stddef.h>
#include <stdint.h>

#define RESULT (*(volatile uint32_t *)0x20000000)

void *memcpy(void *dest, const void *src, size_t n);
void *memset(void *s, int c, size_t n);

struct block {
    uint32_t w[8];
};

static uint8_t buf[64];
static uint8_t copy[68];
static struct block s1, s2;

static uint32_t checksum(const uint8_t *p, int n)
{
    uint32_t h = 0;
    for (int i = 0; i < n; i++) {
        h = (h << 1 | h >> 31) ^ p[i];
    }
    return h;
}

int main(void)
{
    for (int i = 0; i < 64; i++) {
        buf[i] = (uint8_t)(i ^ (i >> 3) ^ 0xa5);
    }
    memcpy(copy, buf, 64);
    int ok = checksum(copy, 64) == checksum(buf, 64);
    memcpy(copy + 3, buf, 50);  // an unaligned destination
    ok = ok && copy[3] == buf[0] && copy[52] == buf[49];
    memset(copy + 16, 0, 16);
    ok = ok && copy[16] == 0 && copy[31] == 0 && copy[32] == buf[29];
    for (int i = 0; i < 8; i++) {
        uint32_t b = (uint32_t)i;
        s1.w[i] = b | b << 8 | b << 16 | b << 24;
    }
    s2 = s1;
    s1 = s2;
    ok = ok && s2.w[7] == 0x07070707u && s1.w[5] == 0x05050505u;
    // The checksum of the final buffer (the same steps, worked out in
    // Python when the benchmark was written).
    ok = ok && checksum(copy, 68) == 0x066d0714u;
    RESULT = ok ? 0x600D600D : 0xBAD0BAD0;
    return 0;
}
