# Dynamic test ELF for TuxBun ld.so.
# A PIE executable that uses /lib/ld-linux-x86-64.so.2 as interpreter.
# Prints "DYNHELLO_OK\n" via write syscall, then exits.

.section .rodata
msg:
	.ascii "DYNHELLO_OK\n"
.set msglen, . - msg

.section .text
.globl _start
_start:
	# write(1, msg, msglen)
	mov $1, %rax          # sys_write
	mov $1, %rdi          # fd = stdout
	lea msg(%rip), %rsi   # buffer
	mov $msglen, %rdx     # count
	syscall

	# exit(0)
	mov $60, %rax         # sys_exit
	xor %rdi, %rdi        # status = 0
	syscall
