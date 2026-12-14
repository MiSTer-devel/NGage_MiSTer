/* QDProbe.app: one code section, in the order the Symbian OS 6.1 loader
   expects: .text, the import address table, constants, the export directory.
   A DLL of that system can have no writable data: .data and .bss must be empty. */
ENTRY(_E32Dll)
SECTIONS
{
	. = 0x10000000;
	__code_start = .;
	.text : {
		KEEP(*(.entry))
		*(.text .text.*)
		*(.glue_7 .glue_7t .v4_bx)
		KEEP(*(.stubs))
		. = ALIGN(4);
	}
	__text_end = .;
	.iat : {
		__iat_euser = .;  KEEP(*(.iat.euser))  __iat_euser_end = .;
		__iat_efsrv = .;  KEEP(*(.iat.efsrv))  __iat_efsrv_end = .;
		__iat_hal = .;    KEEP(*(.iat.hal))    __iat_hal_end = .;
		LONG(0)
	}
	.rodata : {
		*(.rodata .rodata.*)
		. = ALIGN(4);
	}
	.edata : {
		__export_dir = .;
		LONG(NewApplication - __code_start)
	}
	__code_end = .;
	.data : { *(.data .data.*) }
	.bss : { *(.bss .bss.* COMMON) }
	__image_end = .;
	ASSERT(__image_end == __code_end, "a Symbian OS 6.1 DLL cannot have .data or .bss")
	/DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) *(.ARM.attributes) *(.comment) *(.note*) }
}
