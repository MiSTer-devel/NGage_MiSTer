@ SPDX-License-Identifier: GPL-3.0-or-later
@ ARMv4 table call nested in a BL. The LDR should supply a return
@ address for the leaf and leave the outer caller on the stack.
@@ bench: --arm9-cycles --arm9-cycle-model units/arm9_indirect-cycles.txt
    .include "test.inc"
    .include "mmu.inc"

    .text
    .arm
    .global test_main
test_main:
    stmfd sp!,{r4-r11,lr}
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
    mov r3,#0
    adr r5,table
    mov r7,#5
1:  mov r8,r8
    .balign 16
start_calls:
    mov r8,#64
2:  bl dispatch
    subs r8,r8,#1
    bne 2b
end_calls:
    subs r7,r7,#1
    bne 1b
    CHECK r3,320
    CHECKPOINT
    ldmfd sp!,{r4-r11,pc}
    .ltorg
    .balign 16
dispatch:
    mov r4,lr
    mov lr,pc
    ldr pc,[r5]
    mov lr,r4
    bx lr

    .balign 16
leaf:
    add r3,r3,#1
    mov pc,lr
table:
    .word leaf

    .section .rodata
    .balign 4
    .word 0x59433941,0x31574f44,1
    .word start_calls,end_calls,1,name_calls,5
name_calls: .asciz "indirect"
