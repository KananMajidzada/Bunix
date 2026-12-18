# TuxBun socket syscall test: a static Linux binary with no libc.
# Exercises socket/bind/listen/accept/connect/sendto/close through the
# TuxBun translation table onto the Bunix net stack.
#
# - socket(AF_INET, SOCK_STREAM) -> valid fd
# - connect(fd, 10.0.2.15:80) -> 0 (SYN sent, returns success)
# - sendto(fd, ...) -> negative (EPIPE: connection not yet established)
# - close(fd) -> 0
# - socket -> bind(0.0.0.0:8080) -> 0 -> listen -> 0
# - accept(fd) -> blocks then returns error (no peer) without hanging
# - close(fd) -> 0; prints SOCK_OK
#
# Syscall numbers: socket=41, bind=49, listen=50, accept=43, connect=42,
# sendto=44, close=3, write=1, exit=60.

	.text
	.globl _start
_start:
	# ---- socket(AF_INET=2, SOCK_STREAM=1, 0) -> fd1 ----
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	test %rax, %rax
	jl fail1
	mov %rax, %rbx			# rbx = fd1

	# ---- connect(fd1, 10.0.2.15:80, 16) -> 0 ----
	mov $42, %rax
	mov %rbx, %rdi
	lea conn_addr(%rip), %rsi
	mov $16, %rdx
	syscall
	test %rax, %rax
	jnz fail2

	# ---- sendto(fd1, "ping", 4, 0, NULL, 0) -> negative (not ESTAB) ----
	mov $44, %rax
	mov %rbx, %rdi
	lea ping(%rip), %rsi
	mov $4, %rdx
	xor %r10, %r10
	xor %r8, %r8
	xor %r9, %r9
	syscall
	test %rax, %rax
	jns fail3

	# ---- close(fd1) -> 0 ----
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail4

	# ---- socket(AF_INET, SOCK_STREAM) -> fd2 ----
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	test %rax, %rax
	jl fail5
	mov %rax, %rbx			# rbx = fd2

	# ---- bind(fd2, 0.0.0.0:8080, 16) -> 0 ----
	mov $49, %rax
	mov %rbx, %rdi
	lea listen_addr(%rip), %rsi
	mov $16, %rdx
	syscall
	test %rax, %rax
	jnz fail6

	# ---- listen(fd2, 5) -> 0 ----
	mov $50, %rax
	mov %rbx, %rdi
	mov $5, %rsi
	syscall
	test %rax, %rax
	jnz fail7

	# ---- accept(fd2, NULL, NULL) -> blocks then error (no peer) ----
	mov $43, %rax
	mov %rbx, %rdi
	xor %rsi, %rsi
	xor %rdx, %rdx
	syscall
	test %rax, %rax
	jns fail8			# accept must not return a valid fd here

	# ---- close(fd2) -> 0 ----
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9

	# ---- write(1, "SOCK_OK\n", 8); exit(0) ----
	mov $1, %rax
	mov $1, %rdi
	lea okmsg(%rip), %rsi
	mov $8, %rdx
	syscall
	mov $60, %rax
	xor %rdi, %rdi
	syscall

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
fail5:
	lea failmsg5(%rip), %rsi
	jmp failout
fail6:
	lea failmsg6(%rip), %rsi
	jmp failout
fail7:
	lea failmsg7(%rip), %rsi
	jmp failout
fail8:
	lea failmsg8(%rip), %rsi
	jmp failout
fail9:
	lea failmsg9(%rip), %rsi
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
	.ascii "SOCK_OK\n"
failmsg1:
	.ascii "SOCKFAIL1\n"
failmsg2:
	.ascii "SOCKFAIL2\n"
failmsg3:
	.ascii "SOCKFAIL3\n"
failmsg4:
	.ascii "SOCKFAIL4\n"
failmsg5:
	.ascii "SOCKFAIL5\n"
failmsg6:
	.ascii "SOCKFAIL6\n"
failmsg7:
	.ascii "SOCKFAIL7\n"
failmsg8:
	.ascii "SOCKFAIL8\n"
failmsg9:
	.ascii "SOCKFAIL9\n"

	.section .data
conn_addr:
	.word 2			# AF_INET
	.word 0x5000		# port 80 (network order)
	.long 0x0A00020F	# 10.0.2.15
listen_addr:
	.word 2			# AF_INET
	.word 0x901F		# port 8080 (network order)
	.long 0			# 0.0.0.0
ping:
	.ascii "ping"
