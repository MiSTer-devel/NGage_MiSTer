@ SPDX-License-Identifier: GPL-3.0-or-later
@ A cache tag can match before the load has a usable response. Sweep
@ the distance to its reader so that it can enter decode on that clock.
@ A reader that misses both the live bypass and register write-through
@ must wait for the registered return, even when the cached word is ready.
@@ bench: +late-dcache
	.include "test.inc"
	.include "mmu.inc"
	.text
	.arm
	.global test_main
test_main:
	stmfd	sp!, {r4-r11, lr}
	bl	mmu_on
	SECT	r1, 0, 3, 0, 3
	SETL1	0, r1
	SECT	r1, 0x00500000, 3, 0, 3
	SETL1	0x00500000, r1
	TLBFLUSH
	mrc	p15, 0, r0, c1, c0, 0
	orr	r0, r0, #CR_C
	orr	r0, r0, #CR_I
	mcr	p15, 0, r0, c1, c0, 0

	ldr	r8, =0x00500000
	mov	r2, #7
	str	r2, [r8]
	ldr	r2, [r8]
	CHECK	r2, 7
	mov	r10, #4
.Lwarm:
	.irp	gap, 0, 1, 2, 3, 4, 5
	mov	r3, #0x5500
	mov	r0, #3
	ldr	r3, [r8]
	.rept	\gap
	nop
	.endr
	add	r0, r3, r0, lsl #1
	CHECK	r0, 13
	.endr
	subs	r10, r10, #1
	bne	.Lwarm
	CHECKPOINT
	ldmfd	sp!, {r4-r11, pc}
	.ltorg
