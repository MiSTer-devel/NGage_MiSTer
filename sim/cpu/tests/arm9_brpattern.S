@ SPDX-License-Identifier: GPL-3.0-or-later
@ A forward conditional branch skips one add in a counted loop.
@ Compare regular patterns and pseudo-random data, as in QDProbe's
@ branch_pattern and branch_random kernels. Count the last two visits.
@@ bench: --arm9-cycles --arm9-cycle-model units/arm9_brpattern-cycles.txt
    .include "test.inc"
    .include "mmu.inc"

    @ r0 = passes, r1 = pattern (bit 0 first)
    .macro PCASE name
case_\name:
    .rept 8
    mov r10,r10
    .endr
start_\name:
    mov r10,r10
1:  movs r1,r1,ror #1
    bcs 2f
    add r3,r3,#1
2:  subs r0,r0,#1
    bne 1b
end_\name:
    mov r10,r10
    mov r10,r10
    bx lr
    .endm

    @ r0 = passes, r1 = seed, r2 = taps of a Galois shift register
    .macro RCASE name, branch:vararg
case_\name:
    .rept 8
    mov r10,r10
    .endr
start_\name:
    mov r10,r10
1:  movs r1,r1,lsr #1
    eorcs r1,r1,r2
    \branch
    add r3,r3,#1
2:  subs r0,r0,#1
    bne 1b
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
1:  lsr r1,r1,#1
    bcs 2f
    add r3,#1
2:  sub r0,#1
    bne 1b
tend_\name:
    mov r6,r6
    mov r6,r6
    bx lr
    .endm

    .macro RUN name, pattern, passes=64
    mov r9,#5
1:  ldr r1,=\pattern
    mov r0,#\passes
    bl case_\name
    subs r9,r9,#1
    bne 1b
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
    mov r3,#0
    RUN never, 0x00000000
    RUN always, 0xffffffff
    RUN alternate, 0x55555555
    RUN pairs, 0x33333333
    RUN two_of_three, 0xdb6db6db, 96
    RUN three_of_four, 0x77777777
    RUN word, 0x9d2c5681
    @ the adds: 5 * (64 + 0 + 32 + 32 + 30 + 16 + 36)
    CHECK r3,1050
    CHECKPOINT
    mov r3,#0
    ldr r2,=0x80200003
    ldr r1,=0xace1ace1
    mov r9,#5
1:  mov r0,#128
    bl case_random
    subs r9,r9,#1
    bne 1b
    mov r4,r3
    mov r5,r1
    mov r3,#0
    ldr r1,=0xace1ace1
    mov r9,#5
1:  mov r0,#128
    bl case_random_ref
    subs r9,r9,#1
    bne 1b
    CHECK r3,640
    eor r5,r5,r1                @ both runs leave the same shift register
    CHECK r5,0
    CHECKPOINT

    mov r3,#0
    adr r11,thumb_done
    ldr r0,=thumb_main+1
    bx r0
thumb_done:
    CHECK r3,80
    CHECKPOINT
    ldmfd sp!,{r4-r11,pc}
    .ltorg

    .balign 16
    PCASE never
    .balign 16
    PCASE always
    .balign 16
    PCASE alternate
    .balign 16
    PCASE pairs
    .balign 16
    PCASE two_of_three
    .balign 16
    PCASE three_of_four
    .balign 16
    PCASE word
    .balign 16
    RCASE random, bcs 2f
    .balign 16
    RCASE random_ref, nop

    @ Thumb: the pattern is shifted out, 32 passes a visit.
    .thumb
    .balign 4
thumb_main:
    mov r5,#5
1:  ldr r1,=0x55555555
    mov r0,#32
    bl tcase_alternate
    sub r5,#1
    bne 1b
    bx r11
    .ltorg
    .balign 16
    TCASE alternate

    .section .rodata
    .balign 4
    .word 0x59433941,0x31574f44,10
    .irp n,never,always,alternate,pairs,two_of_three,three_of_four,word,random,random_ref
    .word start_\n,end_\n,4,name_\n,5
    .endr
    .word tstart_alternate,tend_alternate,4,tname_alternate,5
    .irp n,never,always,alternate,pairs,two_of_three,three_of_four,word,random,random_ref
name_\n: .asciz "\n"
    .endr
tname_alternate: .asciz "thumb_alternate"
