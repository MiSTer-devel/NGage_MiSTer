@ SPDX-License-Identifier: GPL-3.0-or-later
@ Repeat each instruction pattern 16 times. The rotator in S needs a
@ shifted operand one clock before a plain operand in A. Isolate that
@ cost and the other dependencies in arm9_texel, including Thumb shifts.
@ The ARM9 estimates below describe instruction costs, not phone timings.
@@ bench: --arm9-cycles --arm9-cycle-model units/arm9_pairs-cycles.txt
	.include "test.inc"
	.include "mmu.inc"
	.equ	STATE, SCRATCH
	.text
	.arm
	.global	test_main

	.macro	FIVE name
	mov	r11, #5
1:	stmfd	sp!, {r11}
	bl	case_\name
	ldmfd	sp!, {r11}
	subs	r11, r11, #1
	bne	1b
	.endm
	.macro	CASE name
	.balign	16
case_\name:
	stmfd	sp!, {r4-r11, lr}
	bl	registers
	.rept	8
	mov	r10, r10
	.endr
start_\name:
	mov	r10, r10
	.endm
	.macro	ENDCASE name
end_\name:
	mov	r10, r10
	mov	r10, r10
	ldmfd	sp!, {r4-r11, pc}
	.endm
	@ the same in Thumb (r2 = the block of words)
	.macro	TCASE name
	.balign	16
case_\name:
	stmfd	sp!, {r4-r11, lr}
	bl	registers
	mov	r2, r9
	add	r12, pc, #1
	bx	r12
	.thumb
	.rept	8
	mov	r8, r8
	.endr
start_\name:
	mov	r8, r8
	.endm
	.macro	ENDTCASE name
end_\name:
	mov	r8, r8
	mov	r8, r8
	.balign	4
	bx	pc
	nop
	.arm
	ldmfd	sp!, {r4-r11, pc}
	.endm

test_main:
	stmfd	sp!, {r4-r11, lr}
	bl	mmu_on
	ldr	r0, =TTB		@ the RAM cached and buffered
	ldr	r1, =0x00000c1e
	mov	r2, #16
1:	str	r1, [r0], #4
	add	r1, r1, #0x00100000
	subs	r2, r2, #1
	bne	1b
	TLBFLUSH
	mrc	p15, 0, r0, c1, c0, 0
	orr	r0, r0, #(CR_C | CR_W)
	orr	r0, r0, #CR_I
	mcr	p15, 0, r0, c1, c0, 0
	@ the words the cases load: small numbers, and the block's own address
	ldr	r0, =STATE
	mov	r1, #0
	mov	r2, #0
1:	str	r1, [r0, r2]
	add	r2, r2, #4
	cmp	r2, #512
	bne	1b
	str	r0, [r0, #112]
	str	r0, [r0, #292]
	mov	r1, #4
	str	r1, [r0, #136]
	mov	r1, #15
	str	r1, [r0, #156]
	mov	r1, #200
	str	r1, [r0, #296]
	str	r1, [r0, #304]
	mov	r1, #3
	str	r1, [r0, #232]
	FIVE	plain
	FIVE	use_alu
	FIVE	use_far
	FIVE	use_amount
	FIVE	amount
	FIVE	use_value
	FIVE	use_value2
	FIVE	use_plain_of_shift
	FIVE	use_base
	FIVE	use_index
	FIVE	use_mul_rs
	FIVE	use_mul_rm
	FIVE	use_mul_far
	FIVE	mul
	FIVE	mul_use
	FIVE	mul_mul
	FIVE	mul3
	FIVE	shifts
	FIVE	sum_shift
	FIVE	use_store_base
	FIVE	bytes
	FIVE	use_value_s
	FIVE	sum_shift_s
	FIVE	thumb_sum_shift
	FIVE	thumb_use_value
	FIVE	thumb_extend
	CHECKPOINT
	ldmfd	sp!, {r4-r11, pc}
	.ltorg

registers:
	ldr	r0, =STATE
	mov	r1, #15
	mov	r2, #2
	mov	r3, #0
	mov	r4, #1
	mov	r5, #0
	mov	r6, #0x8000
	mov	r7, #0
	mov	r8, #0
	ldr	r9, =STATE
	mov	sl, #100
	mov	fp, #0
	mov	ip, #1
	bx	lr
	.ltorg

	@ two additions: the ARM9 takes 2
	CASE	plain
	.rept	16
	add	r3, r3, r4
	add	r5, r5, r4
	.endr
	ENDCASE	plain

	@ a load, added: the ARM9 takes 3
	CASE	use_alu
	.rept	16
	ldr	lr, [r0, #232]
	add	r3, r3, lr
	.endr
	ENDCASE	use_alu

	@ a load, added two instructions on: the ARM9 takes 3
	CASE	use_far
	.rept	16
	ldr	lr, [r0, #232]
	add	r5, r5, r4
	add	r3, r3, lr
	.endr
	ENDCASE	use_far

	@ a load, as the amount of a shift: the ARM9 takes 4
	CASE	use_amount
	.rept	16
	ldr	lr, [r0, #136]
	orr	ip, fp, ip, lsl lr
	.endr
	ENDCASE	use_amount

	@ a shift by a register: the ARM9 takes 3
	CASE	amount
	.rept	16
	add	r5, r5, r4
	orr	ip, fp, ip, lsl r2
	.endr
	ENDCASE	amount

	@ a load, shifted: the ARM9 takes 3
	CASE	use_value
	.rept	16
	ldr	ip, [r0, #232]
	lsr	lr, ip, #16
	.endr
	ENDCASE	use_value

	@ a load, as the shifted operand of an AND: the ARM9 takes 3
	CASE	use_value2
	.rept	16
	ldr	ip, [r0, #232]
	and	r4, r1, ip, asr #16
	.endr
	ENDCASE	use_value2

	@ a load, as the other operand of it: the ARM9 takes 3
	CASE	use_plain_of_shift
	.rept	16
	ldr	lr, [r0, #156]
	and	r4, lr, r6, asr #16
	.endr
	ENDCASE	use_plain_of_shift

	@ a load, as the base of a load: the ARM9 takes 3
	CASE	use_base
	.rept	16
	ldr	lr, [r0, #112]
	ldr	ip, [lr, r2, lsl #2]
	.endr
	ENDCASE	use_base

	@ a load, as the scaled index of a load: the ARM9 takes 3
	CASE	use_index
	.rept	16
	ldr	ip, [r0, #136]
	ldr	lr, [r9, ip, lsl #2]
	.endr
	ENDCASE	use_index

	@ a load, as the multiplier (a byte): the ARM9 takes 5
	CASE	use_mul_rs
	.rept	16
	ldr	lr, [r0, #296]
	mul	lr, sl, lr
	.endr
	ENDCASE	use_mul_rs

	@ a load, as the multiplicand: the ARM9 takes 5
	CASE	use_mul_rm
	.rept	16
	ldr	lr, [r0, #296]
	mul	ip, lr, sl
	.endr
	ENDCASE	use_mul_rm

	@ a load, multiplied two instructions on: the ARM9 takes 5
	CASE	use_mul_far
	.rept	16
	ldr	lr, [r0, #304]
	and	ip, ip, #255
	mul	lr, ip, lr
	.endr
	ENDCASE	use_mul_far

	@ a multiply by a byte: the ARM9 takes 4
	CASE	mul
	.rept	16
	mul	lr, r2, sl
	add	r5, r5, r4
	.endr
	ENDCASE	mul

	@ a product, added: the ARM9 takes 4
	CASE	mul_use
	.rept	16
	mul	lr, r2, sl
	add	r3, lr, r2
	.endr
	ENDCASE	mul_use

	@ two multiplies: the ARM9 takes 6
	CASE	mul_mul
	.rept	16
	mul	lr, r2, sl
	mul	ip, r2, sl
	.endr
	ENDCASE	mul_mul

	@ the loop's three products: the ARM9 takes 12
	CASE	mul3
	.rept	16
	mul	lr, r2, sl
	add	r3, lr, r2
	mul	lr, r4, sl
	add	r5, lr, r4
	mul	lr, ip, sl
	add	r7, lr, ip
	.endr
	ENDCASE	mul3

	@ the loop's packing of a 4-4-4 colour: the ARM9 takes 5
	CASE	shifts
	.rept	16
	lsr	lr, r3, #12
	lsl	ip, lr, #8
	lsr	lr, r5, #12
	orr	ip, ip, lr, lsl #4
	orr	fp, ip, fp, lsr #12
	.endr
	ENDCASE	shifts

	@ a sum, shifted: the ARM9 takes 2
	CASE	sum_shift
	.rept	16
	add	lr, lr, sl
	lsr	r9, lr, #8
	.endr
	ENDCASE	sum_shift

	@ a load, as the base of a store: the ARM9 takes 3
	CASE	use_store_base
	.rept	16
	ldr	lr, [r0, #292]
	lsl	ip, r8, #1
	strh	fp, [lr, ip]
	.endr
	ENDCASE	use_store_base

	@ two bytes of a word: the ARM9 takes 4
	CASE	bytes
	.rept	16
	lsr	lr, ip, #16
	and	sl, lr, #255
	lsr	lr, ip, #8
	and	fp, lr, #255
	.endr
	ENDCASE	bytes

	@ a load, shifted with S: the ARM9 takes 3
	CASE	use_value_s
	.rept	16
	ldr	ip, [r0, #232]
	movs	lr, ip, lsr #16
	.endr
	ENDCASE	use_value_s

	@ a sum, shifted with S: the ARM9 takes 2
	CASE	sum_shift_s
	.rept	16
	add	lr, lr, sl
	movs	r9, lr, lsr #8
	.endr
	ENDCASE	sum_shift_s

	@ Thumb: a sum, shifted: the ARM9 takes 2
	TCASE	thumb_sum_shift
	.rept	16
	add	r0, r4, r5
	lsl	r1, r0, #8
	.endr
	ENDTCASE	thumb_sum_shift

	@ Thumb: a load, shifted: the ARM9 takes 3
	TCASE	thumb_use_value
	.rept	16
	ldr	r0, [r2, #0]
	lsl	r1, r0, #24
	.endr
	ENDTCASE	thumb_use_value

	@ Thumb: a halfword kept (two shifts, each of the one ahead): the ARM9 takes 2
	TCASE	thumb_extend
	.rept	16
	lsl	r0, r0, #16
	lsr	r0, r0, #16
	.endr
	ENDTCASE	thumb_extend

	.section .rodata
	.balign	4
	.word	0x59433941, 0x31574f44, 26
	.word	start_plain, end_plain, 4, name_plain, 5
	.word	start_use_alu, end_use_alu, 4, name_use_alu, 5
	.word	start_use_far, end_use_far, 4, name_use_far, 5
	.word	start_use_amount, end_use_amount, 4, name_use_amount, 5
	.word	start_amount, end_amount, 4, name_amount, 5
	.word	start_use_value, end_use_value, 4, name_use_value, 5
	.word	start_use_value2, end_use_value2, 4, name_use_value2, 5
	.word	start_use_plain_of_shift, end_use_plain_of_shift, 4, name_use_plain_of_shift, 5
	.word	start_use_base, end_use_base, 4, name_use_base, 5
	.word	start_use_index, end_use_index, 4, name_use_index, 5
	.word	start_use_mul_rs, end_use_mul_rs, 4, name_use_mul_rs, 5
	.word	start_use_mul_rm, end_use_mul_rm, 4, name_use_mul_rm, 5
	.word	start_use_mul_far, end_use_mul_far, 4, name_use_mul_far, 5
	.word	start_mul, end_mul, 4, name_mul, 5
	.word	start_mul_use, end_mul_use, 4, name_mul_use, 5
	.word	start_mul_mul, end_mul_mul, 4, name_mul_mul, 5
	.word	start_mul3, end_mul3, 4, name_mul3, 5
	.word	start_shifts, end_shifts, 4, name_shifts, 5
	.word	start_sum_shift, end_sum_shift, 4, name_sum_shift, 5
	.word	start_use_store_base, end_use_store_base, 4, name_use_store_base, 5
	.word	start_bytes, end_bytes, 4, name_bytes, 5
	.word	start_use_value_s, end_use_value_s, 4, name_use_value_s, 5
	.word	start_sum_shift_s, end_sum_shift_s, 4, name_sum_shift_s, 5
	.word	start_thumb_sum_shift, end_thumb_sum_shift, 4, name_thumb_sum_shift, 5
	.word	start_thumb_use_value, end_thumb_use_value, 4, name_thumb_use_value, 5
	.word	start_thumb_extend, end_thumb_extend, 4, name_thumb_extend, 5
name_plain: .asciz "plain"
name_use_alu: .asciz "use_alu"
name_use_far: .asciz "use_far"
name_use_amount: .asciz "use_amount"
name_amount: .asciz "amount"
name_use_value: .asciz "use_value"
name_use_value2: .asciz "use_value2"
name_use_plain_of_shift: .asciz "use_plain_of_shift"
name_use_base: .asciz "use_base"
name_use_index: .asciz "use_index"
name_use_mul_rs: .asciz "use_mul_rs"
name_use_mul_rm: .asciz "use_mul_rm"
name_use_mul_far: .asciz "use_mul_far"
name_mul: .asciz "mul"
name_mul_use: .asciz "mul_use"
name_mul_mul: .asciz "mul_mul"
name_mul3: .asciz "mul3"
name_shifts: .asciz "shifts"
name_sum_shift: .asciz "sum_shift"
name_use_store_base: .asciz "use_store_base"
name_bytes: .asciz "bytes"
name_use_value_s: .asciz "use_value_s"
name_sum_shift_s: .asciz "sum_shift_s"
name_thumb_sum_shift: .asciz "thumb_sum_shift"
name_thumb_use_value: .asciz "thumb_use_value"
name_thumb_extend: .asciz "thumb_extend"
