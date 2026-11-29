OUTPUT_FORMAT(elf64-x86-64)
ENTRY(_start)

SECTIONS {
	# Linked at 64 MiB; each address space replaces the 4..36 MiB user window.
	. = 0x04000000;

	.multiboot : ALIGN(4) {
		KEEP(*(.multiboot))
	}

	.boot : ALIGN(4096) {
		KEEP(*(.boot))
	}

	.text : ALIGN(4096) {
		KEEP(*(.text))
		*(.text.*)
	}

	.rodata : ALIGN(4096) {
		KEEP(*(.rodata))
		*(.rodata.*)
	}

	.data : ALIGN(4096) {
		PROVIDE_HIDDEN(__data_start = .);
		KEEP(*(.data))
		*(.data.*)
		PROVIDE_HIDDEN(__data_end = .);
	}

	.init_array : ALIGN(8) {
		PROVIDE_HIDDEN(__init_array_start = .);
		KEEP(*(.init_array))
		PROVIDE_HIDDEN(__init_array_end = .);
	}

	.fini_array : ALIGN(8) {
		PROVIDE_HIDDEN(__fini_array_start = .);
		KEEP(*(.fini_array))
		PROVIDE_HIDDEN(__fini_array_end = .);
	}

	# End of the file image; BSS is not stored on disk.
	__image_end = .;

	.bss : ALIGN(4096) {
		PROVIDE_HIDDEN(__bss_start = .);
		KEEP(*(.bss))
		*(.bss.*)
		*(COMMON)
		PROVIDE_HIDDEN(__bss_end = .);
	}

	_kernel_end = .;
}
