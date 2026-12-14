@ SPDX-License-Identifier: GPL-3.0-or-later
@ MCR uses the fourth register read port after leaving decode. Exercise
@ banked sources, an immediate ALU producer and younger stores using the
@ same port. A failed condition still has to release the decode fence.
    .include "test.inc"
    .text
    .arm
    .global test_main
test_main:
    stmfd sp!, {r4-r11,lr}
    mov r4, #SCRATCH
    mov r5, #0x55
    mov r8, #0x88
    mov lr, #0x14
    mcr p15, 0, lr, c3, c0, 0
    str r5, [r4]
    mrc p15, 0, r0, c3, c0, 0
    CHECK r0, 0x14
    ldr r1, [r4]
    CHECK r1, 0x55

    msr cpsr_c, #0xd1
    mov r8, #0x81
    mcr p15, 0, r8, c3, c0, 0
    mov lr, #0x91
    cmp r8, #0x81
    mcrne p15, 0, lr, c3, c0, 0
    stmeq r4, {r8,lr}
    mrc p15, 0, r2, c3, c0, 0
    CHECK r2, 0x81
    ldmia r4, {r0,r1}
    CHECK r0, 0x81
    CHECK r1, 0x91
    mcr p15, 0, lr, c3, c0, 0
    msr cpsr_c, #0xd3
    mrc p15, 0, r3, c3, c0, 0
    CHECK r3, 0x91
    CHECK lr, 0x14
    CHECK r8, 0x88

    @ The flags-only MRC resumes decode, then the following MCR fences it.
    mov r6, #0x40000000
    mcr p15, 0, r6, c3, c0, 0
    cmp r6, #0
    mrc p15, 0, APSR_nzcv, c3, c0, 0
    mcreq p15, 0, r8, c3, c0, 0
    mrc p15, 0, r0, c3, c0, 0
    CHECK r0, 0x88
    mov r5, #0
    mcr p15, 0, r5, c3, c0, 0
    CHECKPOINT
    ldmfd sp!, {r4-r11,pc}
