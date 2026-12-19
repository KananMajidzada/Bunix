	.text
	.globl _start
_start:
	# server: socket, bind 127.0.0.1:8080, listen
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	mov %rax, %rbx
	cmp $0, %rax
	jl fail
	mov $49, %rax
	mov %rbx, %rdi
	lea baddr(%rip), %rsi
	mov $16, %rdx
	syscall
	cmp $0, %rax
	jl fail
	mov $50, %rax
	mov %rbx, %rdi
	mov $1, %rsi
	syscall
	cmp $0, %rax
	jl fail
	# client: socket, connect
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	mov %rax, %r12
	cmp $0, %rax
	jl fail
	lea caddr(%rip), %rsi
	mov $42, %rax
	mov %r12, %rdi
	mov $16, %rdx
	syscall
	cmp $0, %rax
	jl fail
	# server accept
	mov $43, %rax
	mov %rbx, %rdi
	xor %rsi, %rsi
	xor %rdx, %rdx
	syscall
	mov %rax, %r13
	cmp $0, %rax
	jl fail
	# CLIENT getsockname
	lea ubuf(%rip), %rsi
	mov $16, %rdx
	mov $53, %rax
	mov %r12, %rdi
	syscall
	cmp $0, %rax
	jl fail
	# CLIENT getpeername
	lea pbuf(%rip), %rsi
	mov $16, %rdx
	mov $54, %rax
	mov %r12, %rdi
	syscall
	cmp $0, %rax
	jl fail
	# CLIENT getsockopt SO_TYPE (SOL_SOCKET=1, SO_TYPE=3)
	mov %r12, %rdi
	mov $1, %rsi		# SOL_SOCKET
	mov $3, %rdx		# SO_TYPE
	lea obuf(%rip), %r10	# optval
	mov $4, %r8		# optlen
	mov $51, %rax		# getsockopt
	syscall
	cmp $0, %rax
	jl fail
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
