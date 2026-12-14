@ SPDX-License-Identifier: GPL-3.0-or-later
@ A load and an independent add, a consumer, a copy or another write.
@ QDProbe's ldr_nouse and ldr_use load r2 four times. Compare reuse of
@ one register with four distinct destinations in ARM and Thumb.
@@ bench: --arm9-cycles --arm9-cycle-model units/arm9_reload-cycles.txt
    .include "test.inc"
    .include "mmu.inc"

    .macro RCASE name
case_\name:
    .rept 8
    mov r10,r10
    .endr
start_\name:
    mov r10,r10
    .endm
    .macro REND name
end_\name:
    mov r10,r10
    mov r10,r10
    bx lr
    .endm
    .macro TCASE name
tcase_\name:
    .rept 8
    mov r6,r6
    .endr
tstart_\name:
    mov r6,r6
    .endm
    .macro TEND name
tend_\name:
    mov r6,r6
    mov r6,r6
    bx lr
    .endm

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
    ldr r1,=SCRATCH
    add r8,r1,#0x100
    mov r0,#7
    str r0,[r1]
    mov r0,#9
    str r0,[r1,#4]
    ldr r0,[r1]
    ldr r0,[r8]

    .irp n,nouse_same,nouse_diff,use_same,use_diff,copy_same,over_same,dead_same
    mov r3,#0
    mov r9,#5
1:  bl case_\n
    subs r9,r9,#1
    bne 1b
    CHECKPOINT
    .endr
    CHECK r2,9
    ldr r0,[r8]
    CHECK r0,7

    adr r11,thumb_done
    ldr r0,=thumb_main+1
    bx r0
thumb_done:
    CHECK r2,9
    CHECKPOINT
    ldmfd sp!,{r4-r11,pc}
    .ltorg

    @ r1 = a cached word (7, then 9 behind it), r8 = a cached line for
    @ the stores.
    .balign 16
    RCASE nouse_same
    .rept 4
    ldr r2,[r1]
    add r3,r3,#1
    .endr
    REND nouse_same

    .balign 16
    RCASE nouse_diff
    ldr r2,[r1]
    add r3,r3,#1
    ldr r4,[r1]
    add r3,r3,#1
    ldr r5,[r1]
    add r3,r3,#1
    ldr r6,[r1]
    add r3,r3,#1
    REND nouse_diff

    .balign 16
    RCASE use_same
    .rept 4
    ldr r2,[r1]
    add r3,r2,#1
    .endr
    REND use_same

    .balign 16
    RCASE use_diff
    ldr r2,[r1]
    add r3,r2,#1
    ldr r4,[r1]
    add r3,r4,#1
    ldr r5,[r1]
    add r3,r5,#1
    ldr r6,[r1]
    add r3,r6,#1
    REND use_diff

    @ A copy through one register.
    .balign 16
    RCASE copy_same
    .rept 4
    ldr r2,[r1]
    str r2,[r8]
    .endr
    REND copy_same

    @ The load's value used, then the register overwritten without a read.
    .balign 16
    RCASE over_same
    .rept 4
    ldr r2,[r1]
    add r3,r2,#1
    mov r2,#0
    .endr
    REND over_same

    @ A load whose value nothing reads, directly behind another.
    .balign 16
    RCASE dead_same
    .rept 4
    ldr r2,[r1]
    ldr r2,[r1,#4]
    .endr
    REND dead_same

    .thumb
    .balign 4
thumb_main:
    ldr r1,=SCRATCH
    mov r7,r1
    add r7,#0xf0
    add r7,#0x10
    .irp n,nouse_same,nouse_diff,use_same,copy_same,over_same,dead_same
    mov r3,#0
    mov r5,#5
1:  bl tcase_\n
    sub r5,#1
    bne 1b
    .endr
    bx r11
    .ltorg

    .balign 16
    TCASE nouse_same
    .rept 4
    ldr r2,[r1]
    add r3,#1
    .endr
    TEND nouse_same

    .balign 16
    TCASE nouse_diff
    ldr r2,[r1]
    add r3,#1
    ldr r4,[r1]
    add r3,#1
    ldr r0,[r1]
    add r3,#1
    ldr r2,[r1]
    add r3,#1
    TEND nouse_diff

    .balign 16
    TCASE use_same
    .rept 4
    ldr r2,[r1]
    add r3,r2,#1
    .endr
    TEND use_same

    .balign 16
    TCASE copy_same
    .rept 4
    ldr r2,[r1]
    str r2,[r7]
    .endr
    TEND copy_same

    .balign 16
    TCASE over_same
    .rept 4
    ldr r2,[r1]
    add r3,r2,#1
    mov r2,#0
    .endr
    TEND over_same

    .balign 16
    TCASE dead_same
    .rept 4
    ldr r2,[r1]
    ldr r2,[r1,#4]
    .endr
    TEND dead_same

    .section .rodata
    .balign 4
    .word 0x59433941,0x31574f44,13
    .irp n,nouse_same,nouse_diff,use_same,use_diff,copy_same,over_same,dead_same
    .word start_\n,end_\n,4,name_\n,5
    .endr
    .irp n,nouse_same,nouse_diff,use_same,copy_same,over_same,dead_same
    .word tstart_\n,tend_\n,4,tname_\n,5
    .endr
    .irp n,nouse_same,nouse_diff,use_same,use_diff,copy_same,over_same,dead_same
name_\n: .asciz "\n"
tname_\n: .asciz "thumb_\n"
    .endr
