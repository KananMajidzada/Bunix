.section .text
.code64

.global bunix_sys_stat
bunix_sys_stat:
	xorq %r8, %r8
	xorq %r9, %r9
	movq $16, %rax
	int $0x80
	ret
