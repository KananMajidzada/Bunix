# Stage 2: memory map, load the kernel above 1 MiB by PIO, enter protected mode,
# then jump with the Multiboot magic and info pointer.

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

	# Probe the UART before printing.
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
	# First place that can print.
	movw $bootmsg, %si
	call puts

	# Without A20, 64 MiB wraps into low memory and overwrites boot code.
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

	movl $0x7D80, %eax	# 0x7C00 + 0x180
	movl 0x08(%eax), %ebx	# the first sector of the kernel
	movl %ebx, lbanow
	movl 0x0C(%eax), %ebx	# how many sectors
	movl %ebx, sectors
	movl $0x04000000, %eax
	movl %eax, dest

loop:
	movl sectors, %eax
	cmpl $0, %eax
	je loaded
	movl $1, %ecx
1:	call read_sectors
	jc diskerr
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

	movl $cmdmsg, %eax
	movl %eax, 0x7010		# the boot command line

	movw $jumpmsg, %si
	call puts

	lgdt gdtdesc
	movl %cr0, %eax
	orl $1, %eax
	movl %eax, %cr0
	.byte 0x66, 0xEA		# a far jump with a thirty-two-bit offset
	.long protected
	.word 0x0008

# A20: fast port first, keyboard controller fallback.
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

# VESA 1024x768x32 linear framebuffer into the Multiboot info.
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
	# Bits 0, 4 and 7: supported, colour, linear framebuffer.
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

# Read %ecx sectors from lbanow into dest; carry on error.
read_sectors:
	pushw %ax
	pushw %cx
	pushw %dx
	movl %ecx, count
1:	movw $0x1F7, %dx
	inb %dx, %al
	testb $0x80, %al		# BSY
	jnz 1b
	testb $0x01, %al		# ERR
	jnz diskerr
	movw $0x1F6, %dx
	movb drive, %al
	outb %al, %dx
	# 400 ns after select before reading registers.
	movw $0x80, %dx
	inb %dx, %al
	movw $0x1F3, %dx
	movb lbanow, %al
	outb %al, %dx
	movw $0x1F4, %dx
	movb lbanow+1, %al
	outb %al, %dx
	movw $0x1F5, %dx
	movb lbanow+2, %al
	outb %al, %dx
	movw $0x1F2, %dx
	movb %cl, %al
	outb %al, %dx
	movw $0x1F7, %dx
	movb $0x20, %al
	outb %al, %dx
	movw $0x80, %dx
	inb %dx, %al
	# Bound the wait; ERR or DF means no data will arrive.
	movw $0x1000, %si
2:	movw $0x1F7, %dx
	inb %dx, %al
	testb $0x80, %al		# BSY
	jnz 2b
	testb $0x21, %al		# ERR or DF
	jnz diskerr
	testb $0x08, %al		# DRQ
	jnz gotdata
	decw %si
	jnz 2b
	jmp diskerr
gotdata:
	# Address override reaches above 1 MiB.
	movl dest, %edi
	movw $0x1F0, %dx
	movl count, %ecx
	shll $8, %ecx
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

hexone:
	andb $0x0F, %al
	cmpb $9, %al
	jbe 1f
	addb $0x37, %al
	ret
1:	addb $0x30, %al
	ret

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

# Protected-mode tail comes last so the code above stays 16-bit.
.code32
protected:
	movw $0x10, %ax
	movw %ax, %ds
	movw %ax, %es
	movw $0x10, %ax
	movw %ax, %ss
	movw $0x5000, %sp
protected2:
	movl $0x7D80, %eax
	movzwl 0x14(%eax), %ecx	# where in the kernel to start
	movl $0x04000000, %edx
	addl %ecx, %edx
	movl $0x7000, %ebx
	movl $0x2BADB002, %eax
	jmp *%edx

.section .data
	.align 8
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
