@ QDBench: entering a loop that is not a function.
@
@ The game loops of the payload bench are cut out of the middle of their
@ functions: they expect values in most registers, a stack frame of their
@ function's, and they run on into whatever follows. bench.c writes a way
@ back behind each loop in the code chunk:
@
@	ldr	sp, [pc]	@ the stack k_ctx had
@	ldr	pc, [pc]	@ k_ctx_ret
@	.word	0		@ set here, once a call
@	.word	k_ctx_ret
@
@ u32 k_ctx(u32 windows, const u32 regs[16], u32 *saved_sp)
@ regs holds r0-r12, sp, lr and the loop's address; saved_sp is the third
@ word of the way back.

	.syntax unified
	.arch armv4t
	.arm
	.section .text.tramp,"ax",%progbits
	.balign 32
	.global k_ctx
	.type k_ctx,%function
k_ctx:
	stmfd	sp!, {r4-r11, lr}
	cmp	r0, #0
	beq	2f
	sub	r3, sp, #12		@ the stack as it is when the loop is entered
	str	r3, [r2]
1:	stmfd	sp!, {r0-r2}
	ldmia	r1, {r0-r12, sp, lr, pc}
	.global k_ctx_ret
k_ctx_ret:
	ldmfd	sp!, {r0-r2}
	subs	r0, r0, #1
	bne	1b
2:	ldmfd	sp!, {r4-r11, lr}
	bx	lr
