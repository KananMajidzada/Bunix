# TuxBun poll/epoll test: a static Linux binary with no libc.
# Exercises poll, epoll_create1, epoll_ctl, epoll_wait, epoll_pwait.
#
# - pipe() -> p[0] (read), p[1] (write)
# - poll(p[0], POLLIN, 100) -> timeout (0 ready)
# - write(p[1], "x", 1)
# - poll(p[0], POLLIN, 100) -> 1 ready
# - epoll_create1(0) -> epfd
# - epoll_ctl(epfd, ADD, p[0], {events=POLLIN})
# - epoll_wait(epfd, events, 10, 100) -> 1 ready (POLLIN)
# - epoll_pwait(epfd, events, 10, 100, NULL) -> 1 ready
# - close all; print POLL_OK
#
# Syscalls: pipe=22, poll=7, write=1, close=3, epoll_create1=232,
# epoll_ctl=233, epoll_wait=281, epoll_pwait=282.

	.text
	.globl _start
_start:
	# ---- pipe(p) ----
	mov $22, %rax
	lea p(%rip), %rdi
	syscall
	test %rax, %rax
	jnz fail1

	# ---- poll(p[0], POLLIN, 100) -> 0 (nothing ready) ----
	mov $7, %rax
	lea poll_fds(%rip), %rdi
	mov $1, %rsi
	mov $100, %rdx
	movl p(%rip), %r10d		# r10d = p[0] (fd)
	movl %r10d, poll_fds(%rip)	# fd = p[0]
	movl $1, poll_fds+4(%rip)	# events = POLLIN
	movl $0, poll_fds+6(%rip)	# revents = 0
	syscall
	test %rax, %rax
	jnz fail2			# should be 0 (timeout)

	# ---- write(p[1], "x", 1) ----
	mov $1, %rax
	movq p+8(%rip), %rdi		# p[1]
	lea xchar(%rip), %rsi
	mov $1, %rdx
	syscall
	test %rax, %rax
	js fail3			# error if negative

	# ---- poll(p[0], POLLIN, 100) -> 1 (data ready) ----
	mov $7, %rax
	lea poll_fds(%rip), %rdi
	mov $1, %rsi
	mov $100, %rdx
	movl p(%rip), %r10d		# r10d = p[0] (fd)
	movl %r10d, poll_fds(%rip)	# fd = p[0]
	movl $1, poll_fds+4(%rip)	# events = POLLIN
	movl $0, poll_fds+6(%rip)	# revents = 0
	syscall
	cmp $1, %rax
	jne fail4

	# ---- epoll_create1(0) -> epfd ----
	mov $232, %rax
	xor %rdi, %rdi
	syscall
	test %rax, %rax
	jl fail5
	movq %rax, epfd(%rip)

	# ---- epoll_ctl(epfd, ADD, p[0], {events=POLLIN}) ----
	mov $233, %rax
	movq epfd(%rip), %rdi
	mov $1, %rsi				# EPOLL_CTL_ADD
	movl p(%rip), %edx			# p[0] (32-bit fd)
	lea epoll_event(%rip), %r10
	movl $1, epoll_event(%rip)		# events = EPOLLIN
	movl p(%rip), %r11d			# p[0] for data.fd
	movl %r11d, epoll_event+8(%rip)	# data.fd = p[0] (32-bit store)
	syscall
	test %rax, %rax
	jnz fail6

	# ---- epoll_wait(epfd, events, 10, 100) -> 1 ready ----
	mov $281, %rax
	mov epfd(%rip), %rdi
	lea epoll_events(%rip), %rsi
	mov $10, %rdx
	mov $100, %r10
	syscall
	cmp $1, %rax
	jne fail7
	# Check event: events should have EPOLLIN (1)
	movq epoll_events(%rip), %rcx
	and $1, %rcx
	cmp $1, %rcx
	jne fail8

	# ---- epoll_pwait(epfd, events, 10, 100, NULL) -> 1 ready ----
	mov $282, %rax
	movq epfd(%rip), %rdi
	lea epoll_events(%rip), %rsi
	mov $10, %rdx
	mov $100, %r10
	xor %r8, %r8
	syscall
	cmp $1, %rax
	jne fail9

	# ---- close all ----
	mov $3, %rax
	movq p(%rip), %rdi
	syscall
	mov $3, %rax
	movq p+8(%rip), %rdi
	syscall
	mov $3, %rax
	movq epfd(%rip), %rdi
	syscall

	# ---- write(1, "POLL_OK\n", 8); exit(0) ----
	mov $1, %rax
	mov $1, %rdi
	lea okmsg(%rip), %rsi
	mov $8, %rdx
	syscall
	mov $60, %rax
	xor %rdi, %rdi
	syscall

fail1: lea failmsg1(%rip), %rsi; jmp failout
fail2: lea failmsg2(%rip), %rsi; jmp failout
fail3: lea failmsg3(%rip), %rsi; jmp failout
fail4: lea failmsg4(%rip), %rsi; jmp failout
fail5: lea failmsg5(%rip), %rsi; jmp failout
fail6: lea failmsg6(%rip), %rsi; jmp failout
fail7: lea failmsg7(%rip), %rsi; jmp failout
fail8: lea failmsg8(%rip), %rsi; jmp failout
fail9: lea failmsg9(%rip), %rsi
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
	.ascii "POLL_OK\n"
failmsg1: .ascii "POLLFAIL1\n"
failmsg2: .ascii "POLLFAIL2\n"
failmsg3: .ascii "POLLFAIL3\n"
failmsg4: .ascii "POLLFAIL4\n"
failmsg5: .ascii "POLLFAIL5\n"
failmsg6: .ascii "POLLFAIL6\n"
failmsg7: .ascii "POLLFAIL7\n"
failmsg8: .ascii "POLLFAIL8\n"
failmsg9: .ascii "POLLFAIL9\n"
xchar:
	.ascii "x"

	.section .data
p:
	.quad 0
	.quad 0
poll_fds:
	.int 0
	.short 1
	.short 0
epfd:
	.quad 0
epoll_event:
	.int 1
	.int 0
	.quad 0
epoll_events:
	.quad 0
	.quad 0
