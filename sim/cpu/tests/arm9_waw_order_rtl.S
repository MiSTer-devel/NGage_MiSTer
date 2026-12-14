@ SPDX-License-Identifier: GPL-3.0-or-later
@ A load followed by a younger writer of the same register. In
@ particular, a second scalar load can enter the pipeline before the
@ first has its data. Check both the immediate reader and the final
@ register value, including a reader between the two writes.
@
@	[access before]		@ lm
@	L: load of r2		@ lm
@	[add r6, r2, #0]	@ cons: a reader of the load
@	[0-2 other instructions]@ gap
@	Y: writer of r2		@ yk
@	add r1, r2, #0		@ a reader of the writer
@	call			@ r2 read from the register file afterwards
@
@ lm: 0 a load miss before, L hits the line that miss evicts; 1 a store
@ miss before, the same; 2 L itself misses; 3 L hits; 4 L is a one-word
@ ldm that misses; 5 a load miss before, L hits another line under it.
@ yk: 0 mov; 1 a load that hits; 2 add of other registers; 3 a load from
@ the line being filled (lm 0-2, 4, 5) or a miss of its own (lm 3); 4 an
@ ldm whose last word is r2; 5 a mov whose condition fails (ARM; in Thumb
@ as 0): the register keeps the load's value.
@ isa: 0 ARM, 1 Thumb. The set's other way is clean or dirty in turn.
@ Each case runs twice (cold and warm I-cache), at the bench latency and
@ at 24. A failure stores case << 8 | pass << 4 | 1 as the first.
@@ qemu: no
	.include "test.inc"
	.include "mmu.inc"
	.equ	UNC, 0x20000000
	.equ	P0, 0x00410E90		@ the literal's value
	.equ	P1, 0x00410ED0		@ the word at P0
	.equ	V3, 0x00000A24		@ the word at P1 + 4
	.equ	V4, 0x44440004		@ the word at the evicting line
	.equ	V5, 0x55550005		@ the word behind it
	.equ	YV, 0x5A
	.equ	XBASE1, 0x00420000
	.equ	XBASE2, 0x00440000
	.equ	RES_FAILS, SIG_DATA
	.equ	RES_FIRST, SIG_DATA + 4
	.equ	RES_CASES, SIG_DATA + 8
	.text
	.arm
	.global	test_main

	@ The sequence, in either instruction set.
	.macro	SEQ isa, lm, yk, cons, gap, lit
	.if \lm == 0
	ldr	r0, [r4]
	ldr	r2, \lit
	.elseif \lm == 1
	str	r3, [r4]
	ldr	r2, \lit
	.elseif \lm == 2
	ldr	r2, [r4]
	.elseif \lm == 3
	ldr	r2, [r5]
	.elseif \lm == 4
	ldmia	r0!, {r2}
	.else
	ldr	r0, [r4]
	ldr	r2, [r5]
	.endif
	.if \cons
	add	r6, r2, #0
	.endif
	.rept	\gap
	mov	r8, r8
	.endr
	.if \yk == 0
	mov	r2, #YV
	.elseif \yk == 1
	ldr	r2, [r7, #4]
	.elseif \yk == 2
	add	r2, r7, #1
	.elseif \yk == 3
	ldr	r2, [r4, #4]
	.elseif \yk == 4
	.if \isa
	ldmia	r7!, {r1, r2}
	.else
	ldmia	r7, {r1, r2}
	.endif
	.else
	.if \isa
	mov	r2, #YV
	.else
	movne	r2, #YV
	.endif
	.endif
	add	r1, r2, #0
	.endm

	@ r0 = the value the load leaves in r2
	.macro	LOADED lm
	.if \lm == 0 || \lm == 1
	ldr	r0, =P0
	.elseif \lm == 2 || \lm == 4
	ldr	r0, =V4
	.else
	ldr	r0, =P1
	.endif
	.endm

	.macro	CASE isa, lm, yk, cons, gap
	mov	r8, #2
.Lagain\@:
	adr	r9, .Llit\@
	mov	r1, #((\yk + \gap) & 1)
	bl	prepare			@ r4 = the evicting line, r5 = P0, r7 = P1, r3 = 0
	ldr	r2, =0x0BADBAD0
	mov	r6, r2
	mov	r1, r2
	mov	r0, r4
	cmp	r4, r4			@ Z set: yk 5's condition fails
	.if \isa
	adr	r12, .Lthumb\@ + 1
	bx	r12
	.thumb
.Lthumb\@:
	SEQ	\isa, \lm, \yk, \cons, \gap, .Llit\@
	bl	.Lcall\@
	adr	r0, .Larm\@
	bx	r0
	.balign	4
.Lcall\@:
	.rept	8
	mov	r8, r8
	.endr
	bx	lr
	.balign	4
	.arm
.Larm\@:
	.else
	SEQ	\isa, \lm, \yk, \cons, \gap, .Llit\@
	bl	.Lcall\@
	b	.Lafter\@
.Lcall\@:
	.rept	8
	mov	r8, r8
	.endr
	mov	pc, lr
	.endif
.Lafter\@:
	.if \yk == 0 || (\yk == 5 && \isa == 1)
	mov	r0, #YV
	.elseif \yk == 1 || \yk == 4
	ldr	r0, =V3
	.elseif \yk == 2
	ldr	r0, =(P1 + 1)
	.elseif \yk == 3
	ldr	r0, =V5
	.else
	LOADED	\lm
	.endif
	eor	r3, r2, r0		@ r2 from the register file
	eor	r1, r1, r0
	orr	r3, r3, r1
	.if \cons
	LOADED	\lm
	eor	r6, r6, r0
	orr	r3, r3, r6
	.endif
	bl	verify
	subs	r8, r8, #1
	bne	.Lagain\@
	add	r10, r10, #1
	b	.Lend\@
	.ltorg
	.balign	256
.Llit\@:
	.word	P0, 0, 0, 0
.Lend\@:
	.endm

test_main:
	stmfd	sp!, {r4-r11, lr}
	bl	mmu_on
	SECT	r1, 0, 3, 0, 3
	SETL1	0, r1
	SECT	r1, 0x00400000, 3, 0, 3
	SETL1	0x00400000, r1
	SECT	r1, 0x00400000, 3, 0, 0
	SETL1	UNC, r1
	SECT	r1, BENCH, 3, 0, 0
	SETL1	BENCH, r1
	TLBFLUSH
	mrc	p15, 0, r0, c1, c0, 0
	orr	r0, r0, #(CR_C | CR_W)
	orr	r0, r0, #CR_I
	mcr	p15, 0, r0, c1, c0, 0
	ldr	r0, =RES_FAILS
	mov	r1, #0
	str	r1, [r0]
	str	r1, [r0, #4]
	mov	r10, #0
	mov	r1, #1
	ldr	r0, =CONFIG
	str	r1, [r0]
config:
	ldr	r0, =CONFIG
	ldr	r1, [r0]
	cmp	r1, #1
	moveq	r1, #0
	movne	r1, #24
	ldr	r0, =BENCH
	str	r1, [r0, #BENCH_LATENCY]
	b	cases
	.ltorg
cases:
	.irp isa, 0, 1
	.irp lm, 0, 1, 2, 3, 4, 5
	.irp yk, 0, 1, 2, 3, 4, 5
	.irp cons, 0, 1
	.irp gap, 0, 1, 2
	CASE	\isa, \lm, \yk, \cons, \gap
	.endr
	.endr
	.endr
	.endr
	.endr
	ldr	r0, =CONFIG
	ldr	r1, [r0]
	subs	r1, r1, #1
	str	r1, [r0]
	bpl	config
	ldr	r0, =BENCH
	mov	r1, #0
	str	r1, [r0, #BENCH_LATENCY]
	ldr	r0, =RES_CASES
	str	r10, [r0]
	ldr	r0, =RES_FIRST
	ldr	r0, [r0]
	CHECK	r0, 0
	mov	r0, #0
	mcr	p15, 0, r0, c7, c10, 0
	ldmfd	sp!, {r4-r11, pc}
	.ltorg

@ r9 = the literal's address, r1 = 1 for a dirty other way. Puts the
@ literal's line in the D-cache as the LRU way of its set, and the lines
@ of P0 and P1. Returns r4 = an uncached line of that set (V4, V5 in
@ memory), r5 = P0, r7 = P1, r3 = 0. No literal load after the
@ invalidation.
prepare:
	mov	r0, #0
	mcr	p15, 0, r0, c7, c10, 0
	ldr	r6, =(UNC + P0 - 0x00400000)
	ldr	r0, =P1
	str	r0, [r6]
	ldr	r6, =(UNC + P1 - 0x00400000)
	ldr	r0, =V3
	str	r0, [r6, #4]
	ldr	r5, =P0
	ldr	r7, =P1
	ldr	r0, =0x1FF0
	and	r0, r9, r0
	ldr	r4, =XBASE2
	add	r4, r4, r0
	ldr	r6, =(UNC - 0x00400000)
	add	r6, r6, r4
	ldr	r0, =V4
	str	r0, [r6]
	ldr	r0, =V5
	str	r0, [r6, #4]
	ldr	r0, =0x1FF0
	and	r0, r9, r0
	ldr	r6, =XBASE1
	add	r6, r6, r0
	mov	r0, #0
	mcr	p15, 0, r0, c7, c6, 0
	ldr	r0, [r5]
	ldr	r0, [r7]
	ldr	r0, [r9]		@ the literal's line
	cmp	r1, #1
	streq	r0, [r6]		@ the other way, MRU (dirty)
	ldr	r0, [r6]
	mov	r3, #0
	mov	pc, lr
	.ltorg

@ r3 = 0 when the case is right; r8 = pass, r10 = case
verify:
	cmp	r3, #0
	moveq	pc, lr
	ldr	r6, =RES_FAILS
	ldr	r1, [r6]
	add	r1, r1, #1
	str	r1, [r6]
	ldr	r1, [r6, #4]
	cmp	r1, #0
	moveq	r1, #1
	orreq	r1, r1, r10, lsl #8
	orreq	r1, r1, r8, lsl #4
	streq	r1, [r6, #4]
	mov	pc, lr
	.ltorg

	.data
	.align	2
CONFIG:	.word	0
