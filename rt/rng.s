.text

# Returns bit 0 if RDRAND is supported (CPUID.1:ECX[30]),
# bit 1 if RDSEED is supported (CPUID.7.0:EBX[18]).
.global rt.cpu_rng_caps
rt.cpu_rng_caps:
	pushq %rbx
	xorl %r8d, %r8d

	xorl %eax, %eax
	cpuid
	movl %eax, %r9d
	cmpl $1, %r9d
	jb .Lcaps_done

	movl $1, %eax
	xorl %ecx, %ecx
	cpuid
	testl $0x40000000, %ecx
	jz .Lcheck_rdseed
	orl $1, %r8d

.Lcheck_rdseed:
	cmpl $7, %r9d
	jb .Lcaps_done

	movl $7, %eax
	xorl %ecx, %ecx
	cpuid
	testl $0x00040000, %ebx
	jz .Lcaps_done
	orl $2, %r8d

.Lcaps_done:
	movl %r8d, %eax
	popq %rbx
	ret

# bool hw_rdseed64(u64 *out)
.global rt.hw_rdseed64
rt.hw_rdseed64:
	movl $64, %ecx
1:	.byte 0x48, 0x0F, 0xC7, 0xF8	# rdseed %rax
	jc 2f
	pause
	decl %ecx
	jnz 1b
	xorl %eax, %eax
	ret
2:	movq %rax, (%rdi)
	movl $1, %eax
	ret

# bool hw_rdrand64(u64 *out)
.global rt.hw_rdrand64
rt.hw_rdrand64:
	movl $10, %ecx
1:	.byte 0x48, 0x0F, 0xC7, 0xF0	# rdrand %rax
	jc 2f
	pause
	decl %ecx
	jnz 1b
	xorl %eax, %eax
	ret
2:	movq %rax, (%rdi)
	movl $1, %eax
	ret

.global rt.rng_irq_save
rt.rng_irq_save:
	pushfq
	popq %rax
	cli
	ret

.global rt.rng_irq_restore
rt.rng_irq_restore:
	pushq %rdi
	popfq
	ret

.global rt.rng_rdtsc
rt.rng_rdtsc:
	rdtsc
	shlq $32, %rdx
	orq %rdx, %rax
	ret

.global rt.rng_zero
rt.rng_zero:
	movq %rdi, %rax
	movq %rsi, %rcx
	xorb %al, %al
	cld
	rep stosb
	ret
