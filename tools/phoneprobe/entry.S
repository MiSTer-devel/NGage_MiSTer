@ Entry points of QDProbe.app, an application DLL for Symbian OS 6.1.
@ The system's AppRun.exe loads the DLL and calls export 1, NewApplication(),
@ on the new process's main thread. The probe runs there and then ends the
@ process: it never becomes an application.

	.syntax unified
	.arch armv4t
	.arm

	.section .entry,"ax",%progbits
	.global _E32Dll
	.type _E32Dll,%function
_E32Dll:				@ the DLL entry point (not called: the header says so)
	mov	r0, #0
	bx	lr

	.global NewApplication
	.type NewApplication,%function
NewApplication:
	stmfd	sp!, {r4-r11, lr}
	mov	r4, sp
	bic	sp, sp, #7		@ the C code is built for an 8-byte aligned stack
	bl	probe_main
	mov	sp, r4
	mov	r0, #0
	bl	User_Exit		@ does not return
	mov	r0, #0
	ldmfd	sp!, {r4-r11, lr}
	bx	lr

@ Import stubs. Each jumps through its slot of the import address table,
@ which holds the ordinal in the file and the address once the DLL is loaded.
@ The table follows .text directly (the loader finds it there).
	.macro IMPORT lib, name, ordinal
	.section .stubs,"ax",%progbits
	.balign 4
	.global \name
	.type \name,%function
\name:
	ldr	ip, 1f
2:	ldr	ip, [pc, ip]
	bx	ip
1:	.word	__imp_\name - (2b + 8)
	.section .iat.\lib,"a",%progbits
__imp_\name:
	.word	\ordinal
	.endm

	IMPORT	euser, User_After, 21			@ User::After(TTimeIntervalMicroSeconds32)
	IMPORT	euser, RChunk_Base, 131			@ RChunk::Base() const
	IMPORT	euser, RHandleBase_Close, 172		@ RHandleBase::Close()
	IMPORT	euser, Mem_Copy, 243			@ Mem::Copy(TAny*, const TAny*, TInt)
	IMPORT	euser, RChunk_CreateLocal, 282		@ RChunk::CreateLocal(TInt, TInt, TOwnerType)
	IMPORT	euser, User_Exit, 397			@ User::Exit(TInt)
	IMPORT	euser, User_FastCounter, 405		@ User::FastCounter()
	IMPORT	euser, User_InfoPrint, 542		@ User::InfoPrint(const TDesC16&)
	IMPORT	euser, UserHal_MachineInfo, 678		@ UserHal::MachineInfo(TDes8&)
	IMPORT	euser, UserHal_MemoryInfo, 694		@ UserHal::MemoryInfo(TDes8&)
	IMPORT	euser, User_TickCount, 1137		@ User::TickCount()
	IMPORT	euser, UserHal_TickPeriod, 1138		@ UserHal::TickPeriod(TTimeIntervalMicroSeconds32&)
	IMPORT	euser, RChunk_CreateLocalCode, 1649	@ RChunk::CreateLocalCode(TInt, TInt, TOwnerType)
	IMPORT	euser, User_IMB_Range, 1650		@ User::IMB_Range(TAny*, TAny*)

	IMPORT	efsrv, RFsBase_Close, 15		@ RFsBase::Close()
	IMPORT	efsrv, RFs_Connect, 18			@ RFs::Connect(TInt)
	IMPORT	efsrv, RFs_Delete, 29			@ RFs::Delete(const TDesC16&)
	IMPORT	efsrv, RFile_Flush, 50			@ RFile::Flush()
	IMPORT	efsrv, RFs_MkDirAll, 85			@ RFs::MkDirAll(const TDesC16&)
	IMPORT	efsrv, RFile_Open, 121			@ RFile::Open(RFs&, const TDesC16&, TUint)
	IMPORT	efsrv, RFile_Read, 136			@ RFile::Read(TDes8&) const
	IMPORT	efsrv, RFile_Replace, 151		@ RFile::Replace(RFs&, const TDesC16&, TUint)
	IMPORT	efsrv, RFile_Write, 194			@ RFile::Write(const TDesC8&)

	IMPORT	hal, HAL_Get, 1				@ HAL::Get(HALData::TAttribute, TInt&)
