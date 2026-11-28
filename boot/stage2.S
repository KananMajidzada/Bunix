# The second stage of the boot.
#
# The boot sector reads this to 0x8000 and jumps to it. Here the memory the
# machine has is found, the kernel is read from the disk, and the kernel is
# started the way a Multiboot loader would: the number 0x2BADB002 in one
# register and the address of the information in another.
#
# The kernel is read with the drive's own ports rather than with a BIOS
# call, because a BIOS call cannot reach past the first megabyte and the
# kernel lives above it.

.code16
.text
.global _start
_start:
	cld
	xorw %ax, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %ss
	movw $0x5000, %sp

	# A UART is optional; find out before printing anything.
	movb $0, serialok
	movw $0x3FB, %dx
	movb $0x03, %al
	outb %al, %dx
	movw $0x3FF, %dx
	movb $0xA5, %al
	outb %al, %dx
	inb %dx, %al
	cmpb $0xA5, %al
	jne 1f
	movb $1, serialok
1:
	# The boot sector has no room for a serial line of its own. This is the
	# first thing that can print, so the boot log starts here.
	movw $bootmsg, %si
	call puts

	# The kernel is linked at 64 MiB. Without A20, an address there wraps
	# into low memory and the image lands on top of the boot code.
	call enable_a20
	# Ask the BIOS for a real linear framebuffer before leaving real mode.
	call setup_video
	# Use the drive the BIOS actually booted from, not a hard-coded master.
	movl $0x7D80, %eax
	movb 0x20(%eax), %al
	andb $1, %al
	shlb $4, %al
	orb $0xE0, %al
	movb %al, drive

	# Where the kernel is, and how much of it there is. The boot sector
	# left the record in memory, and the second stage reads it from there.
	movl $0x7D80, %eax	# 0x7C00 + 0x180
	movl 0x08(%eax), %ebx	# the first sector of the kernel
	movl %ebx, lbanow
	movl 0x0C(%eax), %ebx	# how many sectors
	movl %ebx, sectors
	movl $0x04000000, %eax
	movl %eax, dest

	# The kernel, a piece at a time.
loop:
	movl sectors, %eax
	cmpl $0, %eax
	je loaded
	# One sector at a time, which every drive does.
	movl $1, %ecx
1:	call read_sectors
	jc diskerr
	# On to the next piece.
	movl count, %ecx
	shll $9, %ecx		# a piece is this many bytes
	movl dest, %eax
	addl %ecx, %eax
	movl %eax, dest
	movl lbanow, %eax
	movl count, %ecx
	addl %ecx, %eax
	movl %eax, lbanow
	movl sectors, %eax
	subl count, %eax
	movl %eax, sectors
	jmp loop

loaded:
	movw $readmsg, %si
	call puts

	# The information the kernel reads: how much memory there is, and
	# the map of it. The boot sector asked the BIOS, and left the
	# answers in the record.
	movl $0x45, 0x7000		# memory, a command line, and a map
	cmpb $0, video_ok
	je 1f
	orl $0x1000, 0x7000		# and a linear framebuffer, when the BIOS gave one
1:
	movw $0x400, %ax
	movl %eax, 0x7004		# the memory below the first megabyte
	movl 0x7D98, %eax
	movl %eax, 0x7008		# the memory above it
	movl 0x7D9C, %eax
	movl %eax, 0x702C		# how long the map is
	movl $0x7100, %eax
	movl %eax, 0x7030		# where the map is

	# A disk boot lands at a shell prompt, with the installer one word away.
	# This is a generic boot policy, not a special path for one program.
	movl $cmdmsg, %eax
	movl %eax, 0x7010		# the boot command line

	movw $jumpmsg, %si
	call puts

	# The kernel is written in thirty-two-bit code, so the machine has
	# to be in protected mode before it is started. The table of segments
	# is loaded, the bit that turns on protection is set, and a far jump
	# with a thirty-two-bit offset finishes the change of mode.
	lgdt gdtdesc
	movl %cr0, %eax
	orl $1, %eax
	movl %eax, %cr0
	.byte 0x66, 0xEA		# a far jump with a thirty-two-bit offset
	.long protected
	.word 0x0008

# Opens the A20 gate so that the kernel can be read above one megabyte. Most
# chipsets have the fast port; the keyboard controller is the fallback.
enable_a20:
	pushw %ax
	pushw %dx
	pushw %cx
	movw $0x92, %dx
	inb %dx, %al
	orb $2, %al
	outb %al, %dx
	inb %dx, %al
	testb $2, %al
	jnz 1f
	movw $0x1000, %cx
2:	movw $0x64, %dx
	inb %dx, %al
	testb $2, %al
	jz 3f
	loop 2b
	jmp 1f
3:	movb $0xD1, %al
	outb %al, %dx
	movw $0x1000, %cx
4:	movw $0x64, %dx
	inb %dx, %al
	testb $2, %al
	jz 5f
	loop 4b
	jmp 1f
5:	movb $0xDF, %al
	movw $0x60, %dx
	outb %al, %dx
1:	popw %cx
	popw %dx
	popw %ax
	ret

# Asks VESA BIOS for a 1024x768 32-bit linear framebuffer, and puts the
# answer where the kernel's Multiboot information expects it. A card with no
# VESA BIOS simply leaves the old QEMU-only fallback in place.
setup_video:
	pushw %ax
	pushw %dx
	pushw %es
	movb $0, video_ok
	movw $0x4F02, %ax
	movw $0x4118, %bx		# 1024x768x32, linear framebuffer
	int $0x10
	cmpw $0x004F, %ax
	jne 1f
	movw $0x4F01, %ax
	movw $0x0118, %cx		# the same mode without the flag bit
	movw $0x7E0, %ax
	movw %ax, %es
	xorw %di, %di
	int $0x10
	cmpw $0x004F, %ax
	jne 1f
	# Bit 0 says the mode is supported, bit 4 says it is colour, and bit 7
	# says a linear framebuffer is available.
	movw 0x7E00, %ax
	andw $0x0091, %ax
	cmpw $0x0091, %ax
	jne 1f
	cmpb $0x20, 0x7E1B
	jne 1f
	movl 0x7E2C, %eax		# physical framebuffer address
	movl %eax, 0x6058
	movl $0, 0x605C
	movzwl 0x7E12, %eax		# bytes per scan line
	movl %eax, 0x6060
	movzwl 0x7E14, %eax		# width
	movl %eax, 0x6064
	movzwl 0x7E16, %eax		# height
	movl %eax, 0x6068
	movb 0x7E1B, %al		# bits per pixel
	movb %al, 0x606C
	movb $1, 0x606D		# direct colour RGB
	movl $0x7E00, %eax
	movl %eax, 0x604C		# where the mode information is
	movw $0x0118, 0x6050		# the mode that was set
	movb $1, video_ok
1:	popw %es
	popw %dx
	popw %ax
	ret

# Reads the sectors into the memory at dest. The number of them is in %ecx
# and the first one is in lbanow. The carry flag is set if the drive says no.
read_sectors:
	pushw %ax
	pushw %cx
	pushw %dx
	movl %ecx, count
	# Wait for the drive to be ready: keep going while it is busy.
1:	movw $0x1F7, %dx
	inb %dx, %al
	testb $0x80, %al		# is it busy
	jnz 1b
	testb $0x01, %al		# did it go wrong
	jnz diskerr
	# The drive the boot sector was loaded from, counting in blocks.
	movw $0x1F6, %dx
	movb drive, %al
	outb %al, %dx
	# The drive wants 400 ns after a select before its registers are read.
	movw $0x80, %dx
	inb %dx, %al
	# The number of the sector. The three parts of it have their own
	# places: the first is at 0x1F3, the next at 0x1F4 and the last at
	# 0x1F5. The count of sectors has a place of its own at 0x1F2.
	movw $0x1F3, %dx
	movb lbanow, %al
	outb %al, %dx
	movw $0x1F4, %dx
	movb lbanow+1, %al
	outb %al, %dx
	movw $0x1F5, %dx
	movb lbanow+2, %al
	outb %al, %dx
	# How many sectors to read.
	movw $0x1F2, %dx
	movb %cl, %al
	outb %al, %dx
	# The command: read them.
	movw $0x1F7, %dx
	movb $0x20, %al
	outb %al, %dx
	movw $0x80, %dx
	inb %dx, %al
	# Wait for the data to be there, but not forever on a drive that is
	# unhappy. ERR and DF mean the command never got as far as data.
	movw $0x1000, %si
2:	movw $0x1F7, %dx
	inb %dx, %al
	testb $0x80, %al		# is it busy
	jnz 2b
	testb $0x21, %al		# ERR or DF
	jnz diskerr
	testb $0x08, %al		# is the data ready
	jnz gotdata
	decw %si
	jnz 2b
	jmp diskerr
gotdata:
	# The data itself. The address override lets it reach above the
	# first megabyte, which is where the kernel goes.
	movl dest, %edi
	movw $0x1F0, %dx
	movl count, %ecx
	shll $8, %ecx		# the words in the sectors
	.byte 0xf3, 0x67, 0x6d	# rep insw
	popw %dx
	popw %cx
	popw %ax
	clc
	ret

diskerr:
	movw $errmsg, %si
	call puts
diskstop:
	hlt
	jmp diskstop

# Prints the string at %si, which ends in a zero, on the serial line.
puts:
	pushw %ax
	pushw %dx
	pushw %cx
	cmpb $0, serialok
	je 2f
1:	lodsb
	testb %al, %al
	je 2f
	movb %al, %ah
	movw $0x1000, %cx
3:	movw $0x3FD, %dx
	inb %dx, %al
	testb $0x20, %al
	jnz 4f
	loop 3b
	jmp 2f
4:	movb %ah, %al
	movw $0x3F8, %dx
	outb %al, %dx
	jmp 1b
2:	popw %cx
	popw %dx
	popw %ax
	ret

# Shows the number in %eax on the serial line, in hex.
puthex:
	pushw %ax
	pushw %bx
	pushw %cx
	pushw %dx
	movl %eax, %ebx
	movl $8, %ecx
1:	shrl $4, %ebx
	movb %bl, %al
	andb $0x0F, %al
	call hexone
	call serial
	loop 1b
	popw %dx
	popw %cx
	popw %bx
	popw %ax
	ret

# The low four bits of %al as a character.
hexone:
	andb $0x0F, %al
	cmpb $9, %al
	jbe 1f
	addb $0x37, %al
	ret
1:	addb $0x30, %al
	ret

# Sends the byte in %al out of the serial line.
serial:
	pushw %ax
	pushw %dx
	pushw %cx
	cmpb $0, serialok
	je 2f
	movb %al, %ah
	movw $0x1000, %cx
1:	movw $0x3FD, %dx
	inb %dx, %al
	testb $0x20, %al
	jnz 3f
	loop 1b
	jmp 2f
3:	movb %ah, %al
	movw $0x3F8, %dx
	outb %al, %dx
2:	popw %cx
	popw %dx
	popw %ax
	ret

errmsg:
	.asciz "Bunix: cannot read the disk\r\n"
bootmsg:
	.asciz "Bunix boot\r\n"
readmsg:
	.asciz "Bunix: kernel read\r\n"
jumpmsg:
	.asciz "Bunix: jumping\r\n"
cmdmsg:
	.asciz "wm=none"

# The last part of the boot is in protected mode, so that the kernel can be
# started where it is linked. It comes last, so that the code before it is
# assembled as sixteen-bit code.
.code32
protected:
	movw $0x10, %ax
	movw %ax, %ds
	movw %ax, %es
	movw $0x10, %ax
	movw %ax, %ss
	movw $0x5000, %sp
protected2:
	# The kernel is where it was linked, and the information about the
	# machine is at 0x7000. The number the kernel looks for goes in one
	# register and the address to jump to in another.
	movl $0x7D80, %eax
	movzwl 0x14(%eax), %ecx	# where in the kernel to start
	movl $0x04000000, %edx
	addl %ecx, %edx
	movl $0x7000, %ebx
	movl $0x2BADB002, %eax
	jmp *%edx

.section .data
	.align 8
# A table for protected mode: nothing, a piece of code, and a piece of data.
gdt:
	.quad 0x0000000000000000
	.quad 0x00CF9A000000FFFF
	.quad 0x00CF92000000FFFF
gdtdesc:
	.word gdtdesc - gdt - 1
	.long gdt

lbanow:	.long 0
sectors:	.long 0
count:		.long 0
dest:		.long 0
memlower:	.word 0
memupper:	.long 0
serialok:	.byte 0
video_ok:	.byte 0
drive:		.byte 0xE0
