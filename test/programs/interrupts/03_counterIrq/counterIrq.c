// The cycle counter's compare interrupt, IRQ1 (exception 17): the counter
// raises it when COUNT reaches COMPARE (with STATUS.ENABLE set), and holds
// it until the handler clears STATUS.MATCH (writing 1 to it). The handler
// is a C function, IRQ1_Handler.
//
// Each check sets one bit of the result word at 0x20000000 if it passes:
//   bit 0: the interrupt comes (main waits for it in a loop)
//   bit 1: the handler runs in Handler mode, as exception 17 (it saves
//          the IPSR it reads)
//   bit 2: a handler that clears MATCH runs exactly once per match: no
//          second run, however long main waits after it
//   bit 3: the handler can set the next compare itself: three more
//          interrupts, 300 cycles apart, each run once
//   bit 4: with ENABLE clear, a match doesn't interrupt
//
// So when it halts, the word is 0x1f.

#include <stdint.h>

#define COUNT   (*(volatile uint32_t *)0x40002000)
#define COMPARE (*(volatile uint32_t *)0x40002008)
#define STATUS  (*(volatile uint32_t *)0x4000200C)

#define RESULT  (*(volatile uint32_t *)0x20000000)

#define ENABLE (1u << 0)
#define MATCH  (1u << 1)

static volatile uint32_t runs;
static volatile uint32_t ipsr_seen;
static volatile uint32_t rearm;  // how many more compares the handler sets

void IRQ1_Handler(void)
{
    uint32_t ipsr;
    __asm volatile ("mrs %0, ipsr" : "=r" (ipsr));
    ipsr_seen = ipsr;
    runs = runs + 1;
    if (rearm > 0) {
        rearm = rearm - 1;
        COMPARE = COUNT + 300;
    }
    STATUS = ENABLE | MATCH;  // clear MATCH, keep ENABLE
    // Read STATUS back, so the write is done (and the line is 0) before the
    // return: how long a write takes to reach a peripheral isn't defined, so
    // this is ARM's advice for any handler that clears its interrupt (ARM
    // AN321, Cortex-M memory barriers, section 4.9).
    (void)STATUS;
}

// Wait (a spin loop) until `runs` reaches `n`, or `tries` loops pass.
static int wait_for_runs(uint32_t n, int tries)
{
    for (int i = 0; i < tries; i++) {
        if (runs >= n) {
            return 1;
        }
    }
    return 0;
}

int main(void)
{
    uint32_t result = 0;

    // 0-2. One interrupt, 200 cycles from now.
    COMPARE = COUNT + 200;
    STATUS = ENABLE;
    if (wait_for_runs(1, 1000)) {
        result |= 1 << 0;
    }
    if (ipsr_seen == 17) {
        result |= 1 << 1;
    }
    for (volatile int i = 0; i < 100; i++) {
    }
    if (runs == 1) {
        result |= 1 << 2;
    }

    // 3. The handler sets the next three compares itself.
    rearm = 3;
    COMPARE = COUNT + 200;
    if (wait_for_runs(5, 5000)) {
        for (volatile int i = 0; i < 100; i++) {
        }
        if (runs == 5) {
            result |= 1 << 3;
        }
    }

    // 4. ENABLE clear: a match, but no interrupt (MATCH isn't even set).
    STATUS = MATCH;  // ENABLE 0, and MATCH cleared
    COMPARE = COUNT + 100;
    for (volatile int i = 0; i < 100; i++) {
    }
    if (runs == 5 && (STATUS & MATCH) == 0) {
        result |= 1 << 4;
    }

    RESULT = result;
    return 0;
}
