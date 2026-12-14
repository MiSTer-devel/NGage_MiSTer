@ SPDX-License-Identifier: GPL-3.0-or-later
@ Every ARM predicate, both senses. A passing pair must move all eight
@ registers and update both bases. The failing pair must do neither.
@ Leave the flag write next to the first block, including a transition
@ between opposite NZCV values. Repeating the failed pair also tests
@ transfers admitted behind another block with the flags already stable.
    .include "test.inc"
    .text
    .arm
    .global test_main
    .macro PAIR nzcv, yes, no
    mov r0, #SCRATCH
    mov r1, #SCRATCH
    mov r4, #0x44
    mov r11, #0xbb
    msr cpsr_f, #((15-\nzcv)<<28)
    msr cpsr_f, #(\nzcv<<28)
    stm\no r0!, {r4-r11}
    ldm\no r1!, {r4-r11}
    stm\no r0!, {r4-r11}
    ldm\no r1!, {r4-r11}
    stm\yes r0!, {r4-r11}
    mov r4, #0
    mov r11, #0
    ldm\yes r1!, {r4-r11}
    CHECK r4, 0x44
    CHECK r11, 0xbb
    CHECK r0, (SCRATCH+32)
    CHECK r1, (SCRATCH+32)
    .endm
test_main:
    stmfd sp!, {r4-r11,lr}
    PAIR 4, eq, ne
    PAIR 0, ne, eq
    PAIR 2, cs, cc
    PAIR 0, cc, cs
    PAIR 8, mi, pl
    PAIR 0, pl, mi
    PAIR 1, vs, vc
    PAIR 0, vc, vs
    PAIR 2, hi, ls
    PAIR 6, ls, hi
    PAIR 9, ge, lt
    PAIR 1, lt, ge
    PAIR 0, gt, le
    PAIR 4, le, gt

    @ A flag-producing ALU op immediately followed by a passing store.
    mov r0, #SCRATCH
    mov r1, #0
    cmp r0, r1
    cmp r0, r0
    stmeq r0!, {r4-r11}
    stmne r0!, {r4-r11}
    CHECK r0, (SCRATCH+32)
    CHECKPOINT
    ldmfd sp!, {r4-r11,pc}
