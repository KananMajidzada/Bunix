	.text
	.globl _start
_start:
	# Test AVX instruction (vpxor on ymm)
	vpxor %ymm0, %ymm0, %ymm0

	# write OK
	mov $1, %eax
	mov $1, %edi
	leaq ok(%rip), %rsi
	mov $ok_len, %edx
	syscall

	# exit
	mov $60, %eax
	xor %edi, %edi
	syscall

	.data
ok:	.asciz "AVX OK\n"
ok_len = . - ok