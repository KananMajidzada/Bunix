# The boot sector that puts Bunix on a disk.
#
# The BIOS loads this at 0x7C00 in 16-bit real mode and jumps to it. Its job
# is small: ask the BIOS for the map of memory, read the second stage from
# the disk, and jump to it. The second stage is the one that loads the
# kernel, because a BIOS call cannot reach past the first megabyte and the
# kernel lives above it.
#
# The map is asked for first, because the BIOS will not give it again once
# the disk has been read.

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

	# The map of memory, from the BIOS, in the shape the kernel reads: the
	# size, the base, the length and the kind, twenty-four bytes to a
	# place. The BIOS gives it in another order, so it is put where the
	# kernel looks.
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
	# The BIOS must answer with SMAP in AX, and at least the twenty bytes
	# of base, length and kind that the kernel reads.
	cmpw $0x4150, %ax		# the low half of SMAP
	jne mapdone
	cmpl $20, %ecx
	jb mapdone
	# The map has room for so many places, and no more.
	movw mapdest, %ax
	cmpw $0x7700, %ax
	jae mapdone
	# Store this place before looking at EBX: a zero there means this was
	# the last one, not that this one should be thrown away.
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
	# Only usable memory counts towards the top of RAM. A base plus a
	# length that reaches past four gigabytes cannot fit in mem_upper,
	# so it is left out rather than wrapped around.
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
	# The last place is marked with a zero, now that it has been stored.
	cmpl $0, %ebx
	jz mapdone
	jmp maploop
mapdone:
	# How much memory there is above the first megabyte, and how long the
	# map is. Both go in the record, for the second stage.
	movl highest, %eax
	subl $0x100000, %eax
	shrl $10, %eax
	movl %eax, 0x7D98
	movl maplen, %eax
	movl %eax, 0x7D9C

	# The second stage normally sits in the four sectors after this one, but
	# a GPT disk needs those sectors for its header and partition entries.
	# The installer leaves the real place in the record; one means the old
	# CHS read, anything else means an LBA read through a disk address packet.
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
	movb $4, %al		# how many sectors
	movw $0x0002, %cx	# the cylinder and the sector
	xorw %dx, %dx		# the head
	movb bootdrive, %dl	# the drive
	int $0x13
	jc diskerr
stage2go:
	# On to the second stage.
	ljmp $0x0000, $0x8000

diskerr:
	jmp diskstop
diskstop:
	hlt
	jmp diskstop

.section .data
	# The record the installer fills in. It is at a fixed place in the
	# sector, so that the installer can find it without knowing anything
	# about the code, and so that the second stage can read it from the
	# copy of this sector that is in memory.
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
