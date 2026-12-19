# Minimal dynamic linker (ld.so) for TuxBun.
# Loads the main program (dynhello) from disk into the brk-mapped region
# starting at hbase = brk(0), then jumps to hbase + entry.
#
# Stack on entry: [argc, argv0_ptr, NULL, auxv(key,val)...]
# Auxv: AT_ENTRY(9) = main program link-time entry VA.
#
# Syscall convention: rax=#, rdi/rsi/rdx/r10 = args, rax = return.
# Syscall clobbers rcx/r11; keep long-lived state in memory globals.

.section .text
.globl _start
_start:
	# ---- Parse stack: skip argc, get argv[0] (path pointer) ----
	add $8, %rsp				# skip argc
	mov (%rsp), %rsi			# rsi = argv[0] pointer (path on stack)
	mov %rsi, g_path(%rip)		# save path pointer
	add $16, %rsp				# skip argv[0], argv[1]=NULL
	add $8, %rsp				# skip envp[0]=NULL

	# ---- Parse auxv for AT_ENTRY(9) -> g_entry ----
	xor %rdx, %rdx				# entry = 0
auxv_loop:
	mov (%rsp), %rax			# key
	test %rax, %rax
	jz auxv_done
	cmp $9, %rax				# AT_ENTRY
	je av_entry
	add $16, %rsp
	jmp auxv_loop
av_entry:
	add $8, %rsp
	mov (%rsp), %rdx			# entry value
	add $8, %rsp
	jmp auxv_loop
auxv_done:
	mov %rdx, g_entry(%rip)

	# ---- openat(AT_FDCWD=-100, path, O_RDONLY=0) -> fd ----
	mov $257, %rax
	mov $-100, %rdi
	mov g_path(%rip), %rsi
	xor %rdx, %rdx
	syscall
	test %rax, %rax
	jl ld_fail
	mov %rax, g_fd(%rip)

	# ---- read ELF header (64 bytes) ----
	sub $64, %rsp
	mov g_fd(%rip), %rdi
	mov %rsp, %rsi
	mov $64, %rdx
	xor %rax, %rax				# read(0)
	syscall
	test %rax, %rax
	jl ld_fail
	cmp $64, %rax
	jl ld_fail
	# e_phoff(32, 8B), e_phentsz(54, 2B), e_phnum(56, 2B)
	mov 32(%rsp), %rax
	mov %rax, g_ephoff(%rip)
	movzwl 54(%rsp), %eax
	mov %rax, g_ephentsz(%rip)
	movzwl 56(%rsp), %eax
	mov %rax, g_ephnum(%rip)
	add $64, %rsp				# discard header buffer

	# ---- phdr buffer size = e_phnum * e_phentsz (16-aligned) ----
	mov g_ephnum(%rip), %rax
	imul g_ephentsz(%rip), %rax
	mov %rax, g_phdrsz(%rip)
	add $15, %rax
	and $-16, %rax
	sub %rax, %rsp				# allocate buffer on stack
	mov %rsp, g_phdbuf(%rip)		# save buffer base

	# ---- pread64(fd, buf, phdrsz, e_phoff) ----
	mov g_fd(%rip), %rdi
	mov g_phdbuf(%rip), %rsi
	mov g_phdrsz(%rip), %rdx
	mov g_ephoff(%rip), %r10
	mov $17, %rax				# pread64
	syscall
	test %rax, %rax
	jl ld_fail

	# ---- Pass 1: total = page_align(max(vaddr + memsz) over PT_LOAD) ----
	xor %r12, %r12				# index = 0
	xor %r13, %r13				# max end = 0
pass1_loop:
	cmp g_ephnum(%rip), %r12
	jge pass1_done
	mov %r12, %rax
	imul g_ephentsz(%rip), %rax		# rax = index * entsz
	mov g_phdbuf(%rip), %rsi		# rsi = buffer base
	add %rsi, %rax				# rax = &phdr[index]
	mov (%rax), %edx			# p_type
	cmp $1, %edx				# PT_LOAD
	jne pass1_next
	mov 16(%rax), %rdi			# p_vaddr
	mov 40(%rax), %rsi			# p_memsz
	add %rsi, %rdi				# end = vaddr + memsz
	cmp %r13, %rdi
	cmovg %rdi, %r13
pass1_next:
	add $1, %r12
	jmp pass1_loop
pass1_done:
	add $4095, %r13
	and $-4096, %r13
	mov %r13, g_total(%rip)
	mov %r13, %rbx				# rbx = total

	# ---- brk(0) -> hbase ----
	mov $12, %rax
	xor %rdi, %rdi
	syscall
	test %rax, %rax
	jl ld_fail
	mov %rax, g_hbase(%rip)
	mov %rax, %rbp				# rbp = hbase

	# ---- brk(hbase + total) -> map pages ----
	add %rbx, %rbp				# rbp = hbase + total
	mov %rbp, %rdi
	mov $12, %rax				# brk(addr)
	syscall
	test %rax, %rax
	jl ld_fail

	# ---- Pass 2: load each PT_LOAD segment via pread64 ----
	xor %r12, %r12				# index = 0
pass2_loop:
	cmp g_ephnum(%rip), %r12
	jge pass2_done
	mov %r12, %rax
	imul g_ephentsz(%rip), %rax
	mov g_phdbuf(%rip), %rsi		# buffer base
	add %rsi, %rax				# rax = &phdr[index]
	mov (%rax), %edx			# p_type
	cmp $1, %edx
	jne pass2_next
	mov 8(%rax), %r10			# p_offset
	mov 16(%rax), %rdi			# p_vaddr
	mov g_hbase(%rip), %rsi		# rsi = hbase
	add %rdi, %rsi				# rsi = hbase + vaddr (dst)
	mov 32(%rax), %rdx			# p_filesz (count)
	mov g_fd(%rip), %rdi			# rdi = fd
	mov $17, %rax				# pread64
	syscall
	test %rax, %rax
	jl ld_fail
pass2_next:
	add $1, %r12
	jmp pass2_loop
pass2_done:

	# ---- Jump to hbase + entry ----
	mov g_hbase(%rip), %rax
	add g_entry(%rip), %rax
	jmp *%rax

ld_fail:
	mov $1, %rax
	mov $1, %rdi
	lea g_fails(%rip), %rsi
	mov $5, %rdx
	syscall
	mov $60, %rax
	mov $1, %rdi
	syscall

.section .data
g_path:		.quad 0
g_fd:		.quad 0
g_entry:	.quad 0
g_ephoff:	.quad 0
g_ephentsz:	.quad 0
g_ephnum:	.quad 0
g_phdrsz:	.quad 0
g_phdbuf:	.quad 0
g_hbase:	.quad 0
g_total:	.quad 0
g_fails:	.ascii "LD_FAIL\n"
