# TuxBun signal delivery test: a static Linux binary with no libc.
# Installs a handler for signal 1 via rt_sigaction, sends itself the signal
# via kill, then verifies the handler ran (sigflag == 1) and prints SIG_OK.
#
# Syscall numbers: rt_sigaction=13, getpid=39, kill=62, write=1, exit=60,
# rt_sigreturn=15.

	.text
	.globl _start
_start:
	# ---- rt_sigaction(1, &handler, 0, 8) - install handler ----
	lea handler(%rip), %rax
	mov %rax, actbuf(%rip)		# actbuf[0] = handler address
	mov $13, %rax			# rt_sigaction
	mov $1, %rdi			# sig = 1 (SIGHUP)
	lea actbuf(%rip), %rsi		# act = pointer to handler address
	xor %rdx, %rdx			# oldact = 0
	mov $8, %r10			# sigsetsize = 8
	syscall
	test %rax, %rax
	jnz fail1

	# ---- getpid -> pid ----
	mov $39, %rax
	syscall
	test %rax, %rax
	jz fail2
	mov %rax, %rbx			# rbx = pid

	# ---- kill(pid, 1) - queue signal 1 to self ----
	mov $62, %rax			# kill
	mov %rbx, %rdi			# pid
	mov $1, %rsi			# sig = 1
	syscall
	test %rax, %rax
	jnz fail3

	# ---- After return to userspace, signal delivered: handler set sigflag ----
	cmp $1, sigflag(%rip)
	jne fail4

	# ---- write(1, "SIG_OK\n", 8); then loop forever so the process never
	# exits (avoids the post-exit scheduler dead-end that wedges qemu). ----
	mov $1, %rax
	mov $1, %rdi
	lea okmsg(%rip), %rsi
	mov $8, %rdx
	syscall
1:	jmp 1b

# ---- Signal handler: rdi = signum. Set flag, then rt_sigreturn. ----
handler:
	mov $1, sigflag(%rip)		# signal received
	mov $15, %rax			# rt_sigreturn - restore user context
	syscall
	ret				# unreachable

fail1:
	lea failmsg1(%rip), %rsi
	jmp failout
fail2:
	lea failmsg2(%rip), %rsi
	jmp failout
fail3:
	lea failmsg3(%rip), %rsi
	jmp failout
fail4:
	lea failmsg4(%rip), %rsi
	jmp failout

failout:
	mov $1, %rax
	mov $1, %rdi
	mov $9, %rdx
	syscall
	mov $60, %rax
	mov $1, %rdi
	syscall

	.section .rodata
okmsg:
	.ascii "SIG_OK\n"
failmsg1:
	.ascii "SIGFAIL1\n"
failmsg2:
	.ascii "SIGFAIL2\n"
failmsg3:
	.ascii "SIGFAIL3\n"
failmsg4:
	.ascii "SIGFAIL4\n"

	.section .data
actbuf:
	.quad 0
sigflag:
	.quad 0
