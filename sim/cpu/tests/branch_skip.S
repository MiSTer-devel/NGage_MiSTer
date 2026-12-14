@ SPDX-License-Identifier: GPL-3.0-or-later
@ Bcc over one word. Check each consumer immediately at the join,
@ including flags, a pending older load and an instruction in Thumb.
    .include "test.inc"
    .include "mmu.inc"
    .text
    .arm
    .global test_main
test_main:
    stmfd sp!,{r4-r10,lr}
    bl mmu_on
    ldr r0,=TTB
    ldr r1,=0x00000c1e
    mov r2,#16
1:  str r1,[r0],#4
    add r1,r1,#0x00100000
    subs r2,r2,#1
    bne 1b
    TLBFLUSH
    mrc p15,0,r0,c1,c0,0
    orr r0,r0,#(CR_C|CR_W)
    orr r0,r0,#CR_I
    mcr p15,0,r0,c1,c0,0
    ldr r4,=SCRATCH
    mov r5,#9
    str r5,[r4]
    mov r8,#64
    mov r6,#0
    mov r7,#0
    mov r10,#0
loop:
    @ Taken on even iterations. Discard the flag change and the write.
    mov r0,#1
    tst r8,#1
    beq 1f
    adds r0,r0,#4
1:  addeq r6,r6,#1
    add r7,r7,r0
    @ The old load must still supply r1 on the taken path.
    tst r8,#1
    ldr r1,[r4]
    bne 2f
    mov r1,r1,lsl #8
2:  add r10,r10,r1
    @ Non-ALU and PC writers require the full recovery path.
    cmp r8,#0
    bne 3f
    str r8,[r4]
3:  bne 4f
    mov pc,r4
4:  bne 5f
    swi 1
5:  subs r8,r8,#1
    bne loop
    CHECK r6,32
    CHECK r7,192
    CHECK r10,74016
    CHECKPOINT
    adr lr,back
    adr r0,thumb_loop
    add r0,r0,#1
    bx r0
    .thumb
    .align 2
thumb_loop:
    mov r0,#64
    mov r1,#0
    mov r2,#1
    mov r3,#0
6:  tst r0,r2
    beq 7f
    add r1,#1
7:  bne 8f
    add r3,#1
8:  sub r0,#1
    bne 6b
    bx lr
    .arm
    .align 2
back:
    CHECK r1,32
    CHECK r3,32
    CHECKPOINT
    ldmfd sp!,{r4-r10,pc}
