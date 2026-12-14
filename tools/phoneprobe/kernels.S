@ Timing kernels of the phone probe. ARM state, ARMv4T instructions only.
@ Every kernel is  unsigned k(unsigned iters, unsigned a, unsigned b, unsigned c)
@ and runs its body iters times; the harness times it against the 64 Hz tick.

	.syntax unified
	.arch armv4t
	.arm
	.section .text.kernels,"ax",%progbits

	.macro KERNEL name
	.balign 32
	.global \name
	.type \name,%function
\name:
	.endm

	.macro REP4 a:vararg
	\a
	\a
	\a
	\a
	.endm

@ ---- instruction costs -------------------------------------------------

KERNEL k_loop				@ subs + taken branch
1:	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_loop_add4			@ the same with 4 single-cycle adds
1:	REP4 add r1, r1, #1
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_loop_add8			@ ... and with 8
1:	REP4 add r1, r1, #1
	REP4 add r1, r1, #1
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_nt4				@ cmp + four branches never taken
1:	cmp	r0, #0
	beq	9f
	beq	9f
	beq	9f
	beq	9f
	subs	r0, r0, #1
	bne	1b
9:	bx	lr

KERNEL k_tk4				@ four more taken branches, forward
1:	b	2f
	nop
2:	b	3f
	nop
3:	b	4f
	nop
4:	b	5f
	nop
5:	subs	r0, r0, #1
	bne	1b
	bx	lr

@ a = pattern rotated right one bit an iteration; the carry out decides a
@ forward branch over one add. 0 = never taken, ~0 = always, 0x55555555 =
@ alternating.
KERNEL k_brpat
1:	movs	r1, r1, ror #1
	bcs	2f
	add	r3, r3, #1
2:	subs	r0, r0, #1
	bne	1b
	bx	lr

@ a = seed, b = taps of a 32-bit Galois LFSR: the branch follows a random bit.
KERNEL k_brrand
1:	movs	r1, r1, lsr #1
	eorcs	r1, r1, r2
	bcs	2f
	add	r3, r3, #1
2:	subs	r0, r0, #1
	bne	1b
	bx	lr

@ the same LFSR with a nop in the branch's place: the cost without a branch
KERNEL k_brrand_ref
1:	movs	r1, r1, lsr #1
	eorcs	r1, r1, r2
	nop
	add	r3, r3, #1
2:	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_mul4				@ a = Rm, b = Rs (the multiplier that ends early)
1:	REP4 mul r3, r1, r2
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_mla4
1:	REP4 mla r3, r1, r2, r3
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_umull4
1:	REP4 umull r3, ip, r1, r2
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_smull4
1:	REP4 smull r3, ip, r1, r2
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_smlal4
1:	REP4 smlal r3, ip, r1, r2
	subs	r0, r0, #1
	bne	1b
	bx	lr

	.macro LDUSE ld
	\ld	r2, [r1]
	add	r3, r2, #1
	.endm
	.macro LDNOUSE ld
	\ld	r2, [r1]
	add	r3, r3, #1
	.endm

KERNEL k_ldr_use4			@ a = address of a word; the add uses the load
1:	REP4 LDUSE ldr
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_ldr_nouse4			@ the add does not use the load
1:	REP4 LDNOUSE ldr
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_ldrb_use4
1:	REP4 LDUSE ldrb
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_ldrb_nouse4
1:	REP4 LDNOUSE ldrb
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_ldrsh_use4
1:	REP4 LDUSE ldrsh
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_str4				@ four stores into one cached word
1:	REP4 str r2, [r1]
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_stmldm				@ push and pop eight registers
1:	stmfd	sp!, {r4-r11}
	ldmfd	sp!, {r4-r11}
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_call_bx			@ bl + bx lr
	mov	ip, lr
1:	bl	8f
	subs	r0, r0, #1
	bne	1b
	bx	ip
8:	bx	lr

KERNEL k_call_mov			@ bl + mov pc, lr
	mov	ip, lr
1:	bl	8f
	subs	r0, r0, #1
	bne	1b
	bx	ip
8:	mov	pc, lr

KERNEL k_ldrpc				@ a = a word of scratch memory: jump through it
	adr	r2, 2f
	str	r2, [r1]
1:	ldr	pc, [r1]
	nop
2:	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_shreg4				@ shifts by a register amount
1:	REP4 mov r3, r1, lsl r2
	subs	r0, r0, #1
	bne	1b
	bx	lr

KERNEL k_thumb_loop			@ the two-instruction loop in Thumb state
	adr	ip, 1f + 1
	bx	ip
	.thumb
1:	subs	r0, r0, #1
	bne	1b
	bx	lr
	.balign 4
	.arm

@ ---- memory ------------------------------------------------------------

@ a = a node whose first word points at the next node. Four loads an iteration.
KERNEL k_chase4
1:	ldr	r1, [r1]
	ldr	r1, [r1]
	ldr	r1, [r1]
	ldr	r1, [r1]
	subs	r0, r0, #1
	bne	1b
	mov	r0, r1
	bx	lr

@ a = base, b = accesses a pass, c = stride in bytes; iters = passes
KERNEL k_rd_stride
	stmfd	sp!, {r4-r6}
1:	mov	r4, r1
	mov	r5, r2
2:	ldr	r6, [r4], r3
	subs	r5, r5, #1
	bne	2b
	subs	r0, r0, #1
	bne	1b
	ldmfd	sp!, {r4-r6}
	bx	lr

KERNEL k_wr_stride
	stmfd	sp!, {r4-r6}
1:	mov	r4, r1
	mov	r5, r2
2:	str	r6, [r4], r3
	subs	r5, r5, #1
	bne	2b
	subs	r0, r0, #1
	bne	1b
	ldmfd	sp!, {r4-r6}
	bx	lr

KERNEL k_ldst_stride			@ load, then store into the same line
	stmfd	sp!, {r4-r6}
1:	mov	r4, r1
	mov	r5, r2
2:	ldr	r6, [r4]
	str	r6, [r4], r3
	subs	r5, r5, #1
	bne	2b
	subs	r0, r0, #1
	bne	1b
	ldmfd	sp!, {r4-r6}
	bx	lr

KERNEL k_stld_stride			@ store, then load from the same line
	stmfd	sp!, {r4-r6}
	mov	r6, #0
1:	mov	r4, r1
	mov	r5, r2
2:	str	r6, [r4]
	ldr	r6, [r4], r3
	subs	r5, r5, #1
	bne	2b
	subs	r0, r0, #1
	bne	1b
	ldmfd	sp!, {r4-r6}
	bx	lr

@ a = base, b = bursts a pass, c = stores a burst (1..32), each to the next
@ 16 bytes; after a burst 64 turns of an empty loop let a write buffer drain.
KERNEL k_wburst
	stmfd	sp!, {r4-r7}
	mov	r7, #0
1:	mov	r4, r1
	mov	r5, r2
2:	rsb	r6, r3, #32
	add	pc, pc, r6, lsl #2
	nop
	.rept 32
	str	r7, [r4], #16
	.endr
	mov	r6, #64
3:	subs	r6, r6, #1
	bne	3b
	subs	r5, r5, #1
	bne	2b
	subs	r0, r0, #1
	bne	1b
	ldmfd	sp!, {r4-r7}
	bx	lr

@ the same without the stores: the cost of the frame around a burst
KERNEL k_wburst_ref
	stmfd	sp!, {r4-r7}
	mov	r7, #0
1:	mov	r4, r1
	mov	r5, r2
2:	rsb	r6, r3, #32
	add	pc, pc, #0
	nop
	nop
	mov	r6, #64
3:	subs	r6, r6, #1
	bne	3b
	subs	r5, r5, #1
	bne	2b
	subs	r0, r0, #1
	bne	1b
	ldmfd	sp!, {r4-r7}
	bx	lr

@ ---- instruction side ----------------------------------------------------

@ a = entry (a stub), b = stubs a pass, c = stride - 16; iters = passes.
@ The stubs are copies of sled_stub, 16 bytes each, made at run time.
KERNEL k_sled
	stmfd	sp!, {r4-r6, lr}
	mov	r4, r0
	mov	r5, r1
	mov	r6, r2
1:	mov	r1, r6
	mov	r2, r3
	adr	lr, 2f
	mov	pc, r5
2:	subs	r4, r4, #1
	bne	1b
	ldmfd	sp!, {r4-r6, lr}
	bx	lr

	.balign 16
	.global sled_stub
sled_stub:
	subs	r1, r1, #1
	bxeq	lr
	add	pc, pc, r2		@ to this stub + 16 + r2
	nop

@ The second sled's stub: the branch is its second word, so the two words the
@ pipeline fetches behind a taken branch are still inside the stub's 16 bytes.
	.balign 16
	.global sled_stub_b
sled_stub_b:
	subs	r1, r1, #1
	addne	pc, pc, r2		@ to this stub + 12 + r2
	bx	lr
	nop

@ word sum of a range: a = base, b = words (iters is 1)
KERNEL k_sum32
	mov	r0, #0
1:	ldr	r3, [r1], #4
	subs	r2, r2, #1
	add	r0, r0, r3
	bne	1b
	bx	lr
