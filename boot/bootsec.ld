
OUTPUT_FORMAT(elf32-i386)
ENTRY(_start)

SECTIONS {
	. = 0x7C00;

	.text : {
		*(.text)
	}

	. = 0x7D80;

	.data : {
		*(.data)
	}

	. = 0x7E00;

	/DISCARD/ : {
		*(.note.gnu.property)
		*(.note.*)
	}
}
