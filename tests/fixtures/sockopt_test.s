	.text
	.globl _start
_start:
	# init socklen storage
	mov $16, %eax
	mov %eax, alen(%rip)
	mov %eax, plen(%rip)
	mov $4, %eax
	mov %eax, olen(%rip)
	# server: socket, bind 127.0.0.1:8080, listen
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	mov %rax, %rbx		# server fd
	lea baddr(%rip), %rcx
	mov $49, %rax
	mov %rbx, %rdi
	mov %rcx, %rsi
	mov $16, %rdx
	syscall
	mov $50, %rax
	mov %rbx, %rdi
	mov $1, %rsi
	syscall
	# client: socket, connect
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	mov %rax, %r12		# client fd
	lea caddr(%rip), %rsi
	mov $42, %rax
	mov %r12, %rdi
	mov $16, %rdx
	syscall
	# server accept
	mov $43, %rax
	mov %rbx, %rdi
	xor %rsi, %rsi
	xor %rdx, %rdx
	syscall
	mov %rax, %r13		# accepted fd
	# CLIENT getsockname
	lea ubuf(%rip), %rsi
	lea alen(%rip), %rdx	# addrlen = POINTER to storage
	mov $53, %rax		# getsockname
	mov %r12, %rdi
	syscall
	test %rax, %rax
	js fail
	# CLIENT getpeername
	lea pbuf(%rip), %rsi
	lea plen(%rip), %rdx	# addrlen = POINTER to storage
	mov $54, %rax		# getpeername
	mov %r12, %rdi
	syscall
	test %rax, %rax
	js fail
	# CLIENT getsockopt SO_TYPE
	mov %r12, %rdi
	mov $1, %rsi		# SOL_SOCKET
	mov $3, %rdx		# SO_TYPE = 3
	lea obuf(%rip), %r10	# optval
	lea olen(%rip), %r8	# optlen = POINTER to storage
	mov $51, %rax		# getsockopt
	syscall
	test %rax, %rax
	js fail
	# print results
	mov $1, %rax
	mov $1, %rdi
	lea m_ok(%rip), %rsi
	mov $m_ok_len, %rdx
	syscall
	# exit 0
	mov $60, %rax
	xor %rdi, %rdi
	syscall
fail:
	mov $60, %rax
	mov $1, %rdi
	syscall
	.data
baddr:
	.word 2
	.word 0x1f90
	.quad 0x0100007f
	.quad 0
caddr:
	.word 2
	.word 0x1f90
	.quad 0x0100007f
	.quad 0
m_ok:
	.ascii "SOCKOPT OK\n"
m_ok_len = . - m_ok
	.bss
	.lcomm ubuf, 16
	.lcomm pbuf, 16
	.lcomm obuf, 16
	.lcomm alen, 4
	.lcomm plen, 4
	.lcomm olen, 4
