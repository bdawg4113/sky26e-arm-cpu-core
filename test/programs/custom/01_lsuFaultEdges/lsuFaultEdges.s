@ Six recoverable LSU faults: unaligned word load, unaligned halfword store,
@ unmapped load/store and unaligned SysTick load/store. HardFault skips each
@ 16-bit instruction.
@ Check failed loads preserve r0, stores preserve guard words, the instruction
@ after each fault runs, and exactly six handlers ran. No cycle assumptions.
.syntax unified
.cpu cortex-m0
.thumb
.text
    ldr r4, =0x20000000
    movs r0, #0
    str r0, [r4]
    str r0, [r4, #4]
    movs r5, #0
    ldr r6, =0x20000080
    ldr r0, =0x12345678
    str r0, [r6]
    str r0, [r6, #4]
    adds r6, #1
    movs r0, #0x5a
    ldr r0, [r6]
    adds r5, #1
    cmp r0, #0x5a
    bne fail
    strh r0, [r6]
    adds r5, #1
    ldr r6, =0x60000000
    ldr r0, [r6]
    adds r5, #1
    cmp r0, #0x5a
    bne fail
    str r0, [r6]
    adds r5, #1
    ldr r6, =0xe000e011
    ldr r0, [r6]
    adds r5, #1
    cmp r0, #0x5a
    bne fail
    strh r0, [r6]
    adds r5, #1
    cmp r5, #6
    bne fail
    ldr r0, [r4, #4]
    cmp r0, #6
    bne fail
    ldr r6, =0x20000080
    ldr r1, =0x12345678
    ldr r0, [r6]
    cmp r0, r1
    bne fail
    ldr r0, [r6, #4]
    cmp r0, r1
    bne fail
    ldr r0, =0x600d600d
    str r0, [r4]
    udf #0
fail:
    movs r0, #1
    str r0, [r4]
    udf #0
.global HardFault_Handler
.thumb_func
HardFault_Handler:
    mrs r2, msp
    ldr r0, [r2, #24]
    adds r0, #2
    str r0, [r2, #24]
    ldr r2, =0x20000004
    ldr r0, [r2]
    adds r0, #1
    str r0, [r2]
    bx lr
.ltorg
