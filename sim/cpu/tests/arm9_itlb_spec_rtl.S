@ SPDX-License-Identifier: GPL-3.0-or-later
@ No walk for a fetch that is not executed (arm925t_core, WALK_GATE). The
@ ARM9 fetches two instructions behind the one it executes, in a straight
@ line; this pipeline fetches a dozen ahead and through predicted
@ branches. A prediction that is out of date sends a fetch to an address
@ the program does not go to, and if the I-TLB had no entry for it the
@ tables were walked and an entry installed with whatever the address
@ mapped to at that moment.
@
@ EKA1 relies on that never happening. It moves a process's data chunks
@ in and out of one range of addresses at every change of process and
@ invalidates the D-TLB only: no program fetches from another's data, so
@ the I-TLB cannot hold such an entry. SPMark04's FillRate runs code it
@ wrote into its heap; a predicted return into that code while another
@ process was in, with the page's entry gone from the I-TLB (the 64
@ entries of TLB_64 lose one at every install), left an entry for the
@ other process's memory there, and the test was closed with KERN-EXEC 3
@ when it came back (the board, 2026-12-05).
@
@ Here: a page of code at V, with routine A's memory or routine B's
@ behind it by the second-level entry. A call through a register is
@ taught to go to V. Then the I-TLB and the I-cache are emptied, V is
@ given B's memory and the D-TLB alone invalidated; the same call is
@ made with another routine in the register, so that the fetch goes to
@ V by the prediction and is taken back; V is given A's memory again,
@ the D-TLB alone invalidated, and V is called: it must be routine A.
@ Results: SIG_DATA = the routine that ran at the end (0xA), + 4 = I walks
@ during the misled call (0).
@@ qemu: no
	.include "test.inc"
	.include "mmu.inc"
	.equ	BENCH_IWALKS, 0x58
	.equ	COARSE, L2_AREA
	.equ	V, 0x31005000
	.equ	A_PA, 0x00410000
	.equ	B_PA, 0x00411000
	.text
	.arm
	.global	test_main

test_main:
	stmfd	sp!, {r4-r11, lr}
	bl	mmu_on
	SECT	r1, BENCH, 3, 0, 0
	SETL1	BENCH, r1
	ldr	r0, =COARSE
	mov	r1, #0
	mov	r2, #256
1:	str	r1, [r0], #4
	subs	r2, r2, #1
	bne	1b
	ldr	r1, =(COARSE | 0x10 | 1)
	SETL1	V, r1
	@ the two routines, each on its own page of memory
	ldr	r0, =A_PA
	ldr	r1, =0xE3A0000A			@ mov r0, #0xA
	bl	routine
	ldr	r0, =B_PA
	ldr	r1, =0xE3A0000B			@ mov r0, #0xB
	bl	routine
	mrc	p15, 0, r0, c1, c0, 0
	orr	r0, r0, #CR_I
	mcr	p15, 0, r0, c1, c0, 0
	ldr	r11, =BENCH
	ldr	r10, =(COARSE + 5 * 4)		@ V's second-level entry

	@ V is routine A; the call is taught its way there
	ldr	r1, =(A_PA | 0xFFA)
	bl	remap
	mov	r6, #24
2:	ldr	r3, =V
	bl	site
	CHECK	r0, 0xA
	subs	r6, r6, #1
	bne	2b

	@ another process: V is its memory, the I-TLB has nothing for V
	mov	r0, #0
	mcr	p15, 0, r0, c8, c5, 0		@ the I-TLB
	mcr	p15, 0, r0, c7, c5, 0		@ the I-cache
	ldr	r1, =(B_PA | 0xFFA)
	bl	remap
	ldr	r7, [r11, #BENCH_IWALKS]
	adr	r3, local			@ the same call goes elsewhere now
	bl	site
	mov	r8, r0
	.rept	8
	mov	r0, r0
	.endr
	ldr	r0, [r11, #BENCH_IWALKS]
	sub	r7, r0, r7
	CHECK	r8, 0xC				@ the other routine ran

	@ back: V is routine A again, the D-TLB alone is invalidated
	ldr	r1, =(A_PA | 0xFFA)
	bl	remap
	ldr	r3, =V
	bl	site
	ldr	r1, =SIG_DATA
	str	r0, [r1]
	str	r7, [r1, #4]
	CHECK	r0, 0xA
	CHECK	r7, 0
	NOABT
	ldmfd	sp!, {r4-r11, pc}
	.ltorg

@ the one place the call is made from: r3 = where to
	.balign	16
site:
	stmfd	sp!, {lr}
	mov	r0, #0
	mov	lr, pc
	mov	pc, r3
	ldmfd	sp!, {pc}

	.balign	16
local:
	mov	r0, #0xC
	mov	pc, lr

@ r1 = V's second-level entry: written, drained, and the D-TLB invalidated
@ as the kernel does behind a move of a data chunk (the I-TLB is left)
remap:
	str	r1, [r10]
	mov	r0, #0
	mcr	p15, 0, r0, c7, c10, 4
	mcr	p15, 0, r0, c8, c6, 0
	mov	pc, lr

@ r0 = a page of memory, r1 = its first instruction: then mov pc, lr and
@ padding (the page is written through the memory's own addresses)
routine:
	str	r1, [r0]
	ldr	r1, =0xE1A0F00E			@ mov pc, lr
	str	r1, [r0, #4]
	mov	r1, #0
	mov	r2, #8
1:	str	r1, [r0, r2]
	add	r2, r2, #4
	cmp	r2, #64
	bne	1b
	mov	pc, lr
	.ltorg
