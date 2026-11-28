@ Two SVC services use stacked r0/r1 as arguments and return through stacked r0:
@ SVC #1 adds modulo 2^32; SVC #2 computes XOR. The handler decodes the immediate
@ at stacked PC-2 and selects MSP/PSP from EXC_RETURN, not from CONTROL.
@ Self-checks cover both services, repeated calls, overflow, preserved r1/NZCV,
@ and a PSP with bit 2 set (hardware must insert/remove stack-alignment padding).
@ A handler counter prevents a skipped SVC from accidentally passing. No timing
@ assumptions. Only caller-saved registers are modified by the handler.
.syntax unified
.cpu cortex-m0
.thumb
.text
    ldr r4, =0x20000000
    movs r0, #0
    str r0, [r4]
    str r0, [r4, #4]

    movs r0, #17
    movs r1, #25
    cmp r1, #25
    svc #1
    bne fail                       @ exception return must restore flags
    cmp r0, #42
    bne fail
    cmp r1, #25
    bne fail

    movs r0, #0xa5
    movs r1, #0x3c
    svc #2
    cmp r0, #0x99
    bne fail
    cmp r1, #0x3c
    bne fail

    movs r0, #0
    mvns r0, r0
    movs r1, #1
    svc #1
    cmp r0, #0
    bne fail

    @ Repeat using PSP; deliberately only 4-byte aligned.
    ldr r5, =0x20000304
    msr psp, r5
    movs r0, #2
    msr control, r0
    isb
    movs r0, #9
    movs r1, #12
    svc #1
    cmp r0, #21
    bne fail
    mrs r0, psp
    cmp r0, r5
    bne fail

    movs r0, #0x5a
    movs r1, #0xa5
    svc #2
    cmp r0, #0xff
    bne fail
    mrs r0, psp
    cmp r0, r5
    bne fail

    movs r0, #0
    msr control, r0
    isb
    ldr r0, [r4, #4]
    cmp r0, #5
    bne fail
    ldr r0, =0x600d600d
    str r0, [r4]
    udf #0
fail:
    movs r0, #1
    str r0, [r4]
    udf #0

.global SVC_Handler
.thumb_func
SVC_Handler:
    mov r0, lr
    movs r1, #4
    tst r0, r1
    beq from_msp
    mrs r2, psp
    b have_frame
from_msp:
    mrs r2, msp
have_frame:
    ldr r3, [r2, #24]              @ stacked return PC points past SVC
    subs r3, #2
    ldrb r3, [r3]                  @ little-endian SVC immediate
    ldr r0, [r2]
    ldr r1, [r2, #4]
    cmp r3, #1
    beq service_add
    cmp r3, #2
    beq service_xor
    b fail
service_add:
    adds r0, r0, r1
    b service_done
service_xor:
    eors r0, r1
service_done:
    str r0, [r2]                   @ hardware unstack restores this result
    ldr r3, =0x20000004
    ldr r0, [r3]
    adds r0, #1
    str r0, [r3]
    bx lr
.ltorg
