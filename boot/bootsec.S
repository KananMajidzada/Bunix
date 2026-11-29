# Boot sector: ask for the memory map before any disk read, load stage 2, jump.
# Stage 2 loads the kernel above 1 MiB with PIO; BIOS reads cannot reach it.

.code16
.text
.global _start
_start:
	cli
	cld
	xorw %ax, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %ss
	movw $0x7C00, %sp
	movb %dl, bootdrive

	# Repack the BIOS map into the kernel's 24-byte entry order.
	movw $0x7100, mapdest
	movl $0, maplen
	movl $0, highest
	movl $0, %ebx
maploop:
	movl $0xE820, %eax
	movl $0x534D4150, %edx
	movl $24, %ecx
	movw $0x6000, %di
	int $0x15
	jc mapdone
	# Require SMAP and at least 20 bytes of data.
	cmpw $0x4150, %ax		# the low half of SMAP
	jne mapdone
	cmpl $20, %ecx
	jb mapdone
	movw mapdest, %ax
	cmpw $0x7700, %ax
	jae mapdone
	# Store the entry before checking EBX: zero means "last", not "invalid".
	movw mapdest, %di
	movl $20, (%di)
	movl 0x6000, %eax
	movl %eax, 4(%di)
	movl 0x6004, %eax
	movl %eax, 8(%di)
	movl 0x6008, %eax
	movl %eax, 12(%di)
	movl 0x600C, %eax
	movl %eax, 16(%di)
	movl 0x6010, %eax
	movl %eax, 20(%di)
	# Skip usable ranges past 4 GiB; mem_upper cannot hold them.
	movl 0x6010, %eax
	cmpl $1, %eax
	jne 1f
	movl 0x6000, %eax
	addl 0x6008, %eax
	jc 1f
	cmpl highest, %eax
	jbe 1f
	movl %eax, highest
1:	addw $24, %di
	movw %di, mapdest
	addl $24, maplen
	cmpl $0, %ebx
	jz mapdone
	jmp maploop
mapdone:
	movl highest, %eax
	subl $0x100000, %eax
	shrl $10, %eax
	movl %eax, 0x7D98
	movl maplen, %eax
	movl %eax, 0x7D9C

	# Stage 2 usually follows this sector, but GPT needs those sectors. The
	# installer records the real place: 1 means CHS, otherwise LBA.
	movw $0x0800, %ax
	movw %ax, %es
	cmpl $1, stage2lba
	je chsread
	movw $0x7DF0, %si	# a scratch packet inside this sector
	movb $0x10, (%si)
	movb $0, 1(%si)
	movw $4, 2(%si)
	movw $0x8000, 4(%si)
	movw $0, 6(%si)
	movl stage2lba, %eax
	movl %eax, 8(%si)
	movl $0, 12(%si)
	movw $0x4200, %ax
	movb bootdrive, %dl
	int $0x13
	jc diskerr
	jmp stage2go
chsread:
	xorw %bx, %bx
	movb $0x02, %ah		# read sectors
	movb $4, %al
	movw $0x0002, %cx	# the cylinder and the sector
	xorw %dx, %dx		# the head
	movb bootdrive, %dl
	int $0x13
	jc diskerr
stage2go:
	ljmp $0x0000, $0x8000

diskerr:
	jmp diskstop
diskstop:
	hlt
	jmp diskstop

.section .data
	# Fixed record: installer writes it, stage 2 reads the in-memory copy.
	.org 0x00
	.ascii "BUNIX"
	.org 0x08
kernellba:	.long 0
	.org 0x0C
kernelsectors:	.long 0
	.org 0x10
datalba:	.long 0
	.org 0x14
entryoff:	.long 0x1000
	.org 0x18
	.long 0			# the memory above the first megabyte
	.org 0x1C
	.long 0			# the length of the map
	.org 0x20
bootdrive:	.byte 0
serialok:	.byte 0
mapdest:	.word 0
maplen:		.long 0
highest:	.long 0
	.org 0x2C
stage2lba:	.long 1
	.org 0x30
tabletype:	.byte 0
