@ SPDX-License-Identifier: GPL-3.0-or-later
@ MOV without S, shifted logically by 8, 16 or 24, can take Rm late
@ and shift in A. Check the byte moves and the neighboring encodings
@ that stay in S. Exercise each shift with three values.
@ - MOV, with the value coming from the instruction ahead (an addition),
@   from a load ahead, from two instructions ahead and from the register
@   file, against the same shift by a register (which S does);
@ - MOVS, behind an addition and behind a load, its result and its flags
@   against the shift by a register from the same flags (C and V set,
@   then V alone: C comes from the shift, V stays);
@ - Thumb's shifts by a constant, behind an addition and behind a load,
@   their results and N, Z and C against Thumb's shifts by a register.
@ Then what a plain shift must leave alone: the flags, its register when
@ its condition fails; a shift of its own result; and the forms beside it
@ (RRX, by a register).
@ Results: SIG_DATA = the shifts compared.
	.include "test.inc"
	.text
	.arm
	.global	test_main

	@ r4 = the value, r5 = 0, r8 = where it is, r9 = the count, r3 = the
	@ differences so far; \op #\n against \op by r6
	.macro	ONE op, n
	mov	r6, #\n
	mov	r7, r4, \op r6		@ the reference: by a register
	add	r0, r4, r5		@ from the instruction ahead
	mov	r1, r0, \op #\n
	eor	r1, r1, r7
	orr	r3, r3, r1
	ldr	r0, [r8]		@ from a load ahead
	mov	r1, r0, \op #\n
	eor	r1, r1, r7
	orr	r3, r3, r1
	add	r0, r4, r5		@ from two ahead
	add	r2, r5, #1
	mov	r1, r0, \op #\n
	eor	r1, r1, r7
	orr	r3, r3, r1
	mov	r1, r4, \op #\n	@ from the register file
	eor	r1, r1, r7
	orr	r3, r3, r1
	add	r9, r9, #4
	.endm

	@ the same with S: the result and the flags, from the flags \f
	.macro	ONES op, n, f
	mov	r6, #\n
	msr	cpsr_f, #\f
	movs	r7, r4, \op r6
	mrs	r2, cpsr
	msr	cpsr_f, #\f
	add	r0, r4, r5
	movs	r1, r0, \op #\n
	mrs	r0, cpsr
	eor	r1, r1, r7
	orr	r3, r3, r1
	eor	r0, r0, r2
	orr	r3, r3, r0
	msr	cpsr_f, #\f
	ldr	r0, [r8]
	movs	r1, r0, \op #\n
	mrs	r0, cpsr
	eor	r1, r1, r7
	orr	r3, r3, r1
	eor	r0, r0, r2
	orr	r3, r3, r0
	add	r9, r9, #2
	.endm

	@ Thumb. r4 = the value, r5 = 0, r2 = where it is, r9, r10, r11 = 1, 2,
	@ 4; the flags are gathered in r8 and r12 by additions of high
	@ registers, which leave them alone. r3 = the differences.
	.macro	TFLAGS into
	bcc	1f
	add	\into, r9
1:	bne	1f
	add	\into, r10
1:	bpl	1f
	add	\into, r11
1:
	.endm
	.macro	TONE op, n
	mov	r12, r5
	mov	r6, #\n
	add	r7, r4, #0
	\op	r7, r6			@ the reference: by a register
	TFLAGS	r12
	mov	r8, r5
	add	r0, r4, r5		@ behind an addition
	\op	r1, r0, #\n
	TFLAGS	r8
	eor	r1, r7
	orr	r3, r1
	mov	r0, r8
	mov	r1, r12
	eor	r0, r1
	orr	r3, r0
	mov	r8, r5
	ldr	r0, [r2]		@ behind a load
	\op	r1, r0, #\n
	TFLAGS	r8
	eor	r1, r7
	orr	r3, r1
	mov	r0, r8
	mov	r1, r12
	eor	r0, r1
	orr	r3, r0
	.endm

test_main:
	stmfd	sp!, {r4-r11, lr}
	mov	r5, #0
	mov	r9, #0
	mov	r3, #0
	ldr	r10, =values
	mov	r11, #3
	b	again
	.ltorg
again:	ldr	r4, [r10], #4
	mov	r8, r10
	sub	r8, r8, #4		@ r8 = where the value is
	ONE	lsl, 1
	ONE	lsl, 2
	ONE	lsl, 7
	ONE	lsl, 8
	ONE	lsl, 15
	ONE	lsl, 16
	ONE	lsl, 24
	ONE	lsl, 31
	ONE	lsr, 1
	ONE	lsr, 2
	ONE	lsr, 7
	ONE	lsr, 8
	ONE	lsr, 15
	ONE	lsr, 16
	ONE	lsr, 24
	ONE	lsr, 31
	ONE	lsr, 32
	ONE	asr, 1
	ONE	asr, 2
	ONE	asr, 7
	ONE	asr, 8
	ONE	asr, 15
	ONE	asr, 16
	ONE	asr, 24
	ONE	asr, 31
	ONE	asr, 32
	ONE	ror, 1
	ONE	ror, 2
	ONE	ror, 7
	ONE	ror, 8
	ONE	ror, 15
	ONE	ror, 16
	ONE	ror, 24
	ONE	ror, 31
	subs	r11, r11, #1
	bne	again
	ldr	r0, =SIG_DATA
	str	r9, [r0]
	CHECK	r3, 0			@ no shift differed
	CHECK	r9, 408
	b	flagged
	.ltorg

flagged:
	mov	r9, #0
	mov	r3, #0
	ldr	r10, =values
	mov	r11, #3
	b	again_s
	.ltorg
again_s: ldr	r4, [r10], #4
	mov	r8, r10
	sub	r8, r8, #4
	ONES	lsl, 1, 0x30000000
	ONES	lsl, 2, 0x10000000
	ONES	lsl, 7, 0x30000000
	ONES	lsl, 8, 0x10000000
	ONES	lsl, 15, 0x30000000
	ONES	lsl, 16, 0x10000000
	ONES	lsl, 24, 0x30000000
	ONES	lsl, 31, 0x10000000
	ONES	lsr, 1, 0x30000000
	ONES	lsr, 2, 0x10000000
	ONES	lsr, 7, 0x30000000
	ONES	lsr, 8, 0x10000000
	ONES	lsr, 15, 0x30000000
	ONES	lsr, 16, 0x10000000
	ONES	lsr, 24, 0x30000000
	ONES	lsr, 31, 0x10000000
	ONES	lsr, 32, 0x30000000
	ONES	asr, 1, 0x30000000
	ONES	asr, 2, 0x10000000
	ONES	asr, 7, 0x30000000
	ONES	asr, 8, 0x10000000
	ONES	asr, 15, 0x30000000
	ONES	asr, 16, 0x10000000
	ONES	asr, 24, 0x30000000
	ONES	asr, 31, 0x10000000
	ONES	asr, 32, 0x30000000
	ONES	ror, 1, 0x30000000
	ONES	ror, 2, 0x10000000
	ONES	ror, 7, 0x30000000
	ONES	ror, 8, 0x10000000
	ONES	ror, 15, 0x30000000
	ONES	ror, 16, 0x10000000
	ONES	ror, 24, 0x30000000
	ONES	ror, 31, 0x10000000
	subs	r11, r11, #1
	bne	again_s
	ldr	r0, =SIG_DATA
	str	r9, [r0, #4]
	CHECK	r3, 0			@ no result and no flag differed
	CHECK	r9, 204
	b	thumbed
	.ltorg

thumbed:
	mov	r3, #0
	mov	r9, #1
	mov	r10, #2
	mov	r11, #4
	ldr	r2, =values
	mov	r7, #3
1:	ldr	r4, [r2]
	stmfd	sp!, {r2, r7}
	ldr	r0, =(thumb_part + 1)
	mov	lr, pc
	bx	r0
	ldmfd	sp!, {r2, r7}
	add	r2, r2, #4
	subs	r7, r7, #1
	bne	1b
	CHECK	r3, 0			@ Thumb: no result and no flag differed

	@ the flags stay
	mov	r5, #0
	ldr	r4, =0x80000001
	mov	r0, #0
	cmp	r0, #0			@ Z and C set, N and V clear
	add	r1, r4, r5
	mov	r2, r1, lsl #1		@ shifts the top bit out: C must not change
	mrs	r3, cpsr
	mov	r3, r3, lsr #28
	CHECK	r3, 0x6
	CHECK	r2, 0x00000002
	@ the condition fails: the register stays
	mov	r2, #0x55
	cmp	r0, #0
	add	r1, r4, r5
	movne	r2, r1, lsr #4
	CHECK	r2, 0x55
	moveq	r2, r1, lsr #4
	CHECK	r2, 0x08000000
	@ with S and a condition that fails: the flags stay too
	cmp	r0, #0
	add	r1, r4, r5
	movnes	r2, r1, lsl #1
	mrs	r3, cpsr
	mov	r3, r3, lsr #28
	CHECK	r3, 0x6
	@ a shift of its own result, three times
	add	r1, r4, r5
	mov	r1, r1, lsr #4
	mov	r1, r1, lsl #4
	mov	r1, r1, asr #2
	CHECK	r1, 0xe0000000
	@ a plain shift into a shifted operand, an index and a store
	add	r1, r4, r5
	mov	r2, r1, lsr #28
	add	r3, r5, r2, lsl #2
	CHECK	r3, 0x20
	ldr	r6, =values
	add	r1, r5, #4
	mov	r2, r1, lsr #2
	ldr	r3, [r6, r2, lsl #2]
	CHECK	r3, 0x12345678
	@ the flags of a shift into a branch and into a carry
	add	r1, r4, r5
	movs	r2, r1, lsl #1		@ C from the bit shifted out
	adc	r3, r5, #0
	CHECK	r3, 1
	add	r1, r4, r5
	movs	r2, r1, lsr #1		@ 0x40000000, C = 1, not zero, not negative
	movmi	r2, #0
	moveq	r2, #0
	CHECK	r2, 0x40000000
	@ the forms beside it: RRX, by a register
	cmp	r0, #0			@ C set
	add	r1, r4, r5
	mov	r2, r1, rrx		@ C comes in at the top
	CHECK	r2, 0xc0000000
	mov	r6, #4
	add	r1, r4, r5
	mov	r2, r1, lsr r6
	CHECK	r2, 0x08000000
	ldmfd	sp!, {r4-r11, pc}
	.ltorg
values:	.word	0x80000001, 0x12345678, 0xffffffff

	.thumb
	.thumb_func
thumb_part:
	TONE	lsl, 1
	TONE	lsl, 8
	TONE	lsl, 16
	TONE	lsl, 31
	TONE	lsr, 1
	TONE	lsr, 8
	TONE	lsr, 16
	TONE	lsr, 31
	TONE	lsr, 32
	TONE	asr, 1
	TONE	asr, 8
	TONE	asr, 16
	TONE	asr, 31
	TONE	asr, 32
	bx	lr
	.arm
