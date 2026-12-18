# TuxBun futex absolute-timeout test: a static Linux binary with no libc.
#
# FUTEX_WAIT(addr, 0, abs_timeout_in_past) -> must return ETIMEDOUT (-110)
# immediately, not block forever. Uses an absolute timeout of sec=0 (boot time
# 0, definitely in the past once the system has booted).
#
# Syscall numbers: futex=202, write=1, exit=60.
# Futex ops: FUTEX_WAIT=0. Errno: ETIMEDOUT=110 (returned as -110).

	.text
	.globl _start
_start:
	# futex word in .bss, initial value 0.
	mov $0, futex(%rip)

	# ---- FUTEX_WAIT(&futex, 0, &past_ts) -> ETIMEDOUT (-110) ----
	# past_ts = {sec=0, nsec=0} = absolute time 0, already in the past.
	mov $202, %rax			# futex
	lea futex(%rip), %rdi		# uaddr
	mov $0, %rsi			# op = FUTEX_WAIT
	mov $0, %rdx			# val = 0
	lea past_ts(%rip), %r10		# timeout = absolute past
	xor %r8, %r8
	xor %r9, %r9
	syscall
	# rax should be -110 (ETIMEDOUT)
	mov $110, %rcx
	neg %rcx				# rcx = -110
	cmp %rcx, %rax
	jne fail2

	# ---- write(1, "FUTEX_OK\n", 9); exit(0) ----
	mov $1, %rax
	mov $1, %rdi
	lea okmsg(%rip), %rsi
	mov $9, %rdx
	syscall
	mov $60, %rax
	xor %rdi, %rdi
	syscall

fail2:
	lea failmsg2(%rip), %rsi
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
	.ascii "FUTEX_OK\n"
failmsg2:
	.ascii "FUTFAIL2\n"

	.section .bss
	.align 8
futex:
	.quad 0
past_ts:
	.quad 0
	.quad 0
