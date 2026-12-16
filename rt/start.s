.section .multiboot, "a"
.align 4
multiboot_header:
.long 0x1BADB002				/* magic */
.long 0x00010007				/* flags: modules, memory, a.out kludge, video */
.long -(0x1BADB002 + 0x00010007)		/* checksum */
.long multiboot_header
.long 0x04000000
.long 0						/* 0: load the whole file */
.long _kernel_end
.long _start
.long 0						/* graphics mode */
.long 1024
.long 768
.long 32

.section .boot, "ax"
.code32
.global _start
_start:
	cli
	cld
	# Keep the boot info in a register; BSS is about to be cleared.
	xorl %esi, %esi
	cmpl $0x2BADB002, %eax
	jne 1f
	movl %ebx, %esi
1:
	# Clear BSS before building page tables, which live in it.
	movl $__bss_start, %edi
	movl $__bss_end, %ecx
	subl %edi, %ecx
	xorl %eax, %eax
	rep stosb
	movl %esi, mb_info
	/* Clear the three page table pages. */
	xorl %eax, %eax
	leal boot_pml4, %edi
	movl $0x0C00, %ecx
2:	movl %eax, (%edi)
	addl $4, %edi
	decl %ecx
	jnz 2b

	/* Identity map 1 GiB: 512 entries of 2 MiB, present, writable, user. */
	leal boot_pd, %edi
	xorl %ecx, %ecx
	movl $0x00000087, %eax
3:	movl %eax, (%edi)
	addl $0x200000, %eax
	addl $8, %edi
	incl %ecx
	cmpl $512, %ecx
	jb 3b

	/* Link the page directory into the PDPT and the PDPT into the PML4. */
	leal boot_pd, %eax
	orl $0x07, %eax
	movl %eax, boot_pdpt
	leal boot_pdpt, %eax
	orl $0x07, %eax
	movl %eax, boot_pml4

	movl %cr4, %eax
	orl $(1 << 5), %eax
	movl %eax, %cr4
	leal boot_pml4, %eax
	movl %eax, %cr3

	/* Set EFER.LME to request long mode. */
	movl $0xC0000080, %ecx
	rdmsr
	orl $(1 << 8), %eax
	wrmsr

	/* Turn on paging; the CPU enters long mode on the next far jump. */
	movl %cr0, %eax
	orl $(1 << 31), %eax
	movl %eax, %cr0

	lgdt gdt64_ptr
	ljmp $0x08, $long_entry
.code64
long_entry:
	movw $0x10, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %fs
	movw %ax, %gs
	movw $0x10, %ax
	movw %ax, %ss
	# TSS holds the I/O permission map; load it before any port I/O.
	movq $tss, %rax
	movw %ax, gdt64_tss+2
	shrq $16, %rax
	movb %al, gdt64_tss+4
	shrq $8, %rax
	movb %al, gdt64_tss+7
	movb $0x89, gdt64_tss+5		/* available segment */
	# Limit 103 leaves no I/O map; all ports stay allowed.
	movw $103, %ax
	movw %ax, gdt64_tss
	movb $0, gdt64_tss+6
	movw $0x28, %ax
	ltr %ax
	movq $stack_top, %rsp
	xorq %rbp, %rbp
	movl mb_info, %edi
	call rt.start_hare
4:	cli
	hlt
	jmp 4b

.section .data
.align 8
gdt64:
	.quad 0x0000000000000000			/* null */
	.quad 0x00AF9A000000FFFF			/* code, ring 0 */
	.quad 0x00CF92000000FFFF			/* data, ring 0 */
	.quad 0x00AFFA000000FFFF			/* code, ring 3 */
	.quad 0x00CFF2000000FFFF			/* data, ring 3 */
.global gdt64_tss
gdt64_tss:
	.quad 0
	.quad 0
	.quad 0x00CFF2000000FFFF			/* data, ring 3 (sysret) */
	.quad 0x00AFFA000000FFFF			/* code, ring 3 (sysret) */
gdt64_ptr:
	.word gdt64_ptr - gdt64 - 1
	.quad gdt64

.global tss
.align 16
tss:
	.long 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.quad 0
	.word 0
	.word 104
tss_end:

.section .bss
.align 4096
boot_pml4:
	.skip 4096
boot_pdpt:
	.skip 4096
boot_pd:
	.skip 4096
.global boot_pdpt
mb_info:
	.skip 4
.align 16
stack_bottom:
	.skip 16384
stack_top:
