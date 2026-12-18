	# TuxBun smoke test: a static Linux binary with no libc. Exercises the
	# syscall translation table in syscall/tuxbun.ha end to end, then
	# prints TUXBUN_OK. Any failed check prints TUXBUN_FAIL<n> instead.

	.text
	.globl _start
_start:
	# arch_prctl(ARCH_SET_FS=0x1002, tlsbuf); %fs:0 must round-trip.
	mov $158, %rax
	mov $0x1002, %rdi
	lea tlsbuf(%rip), %rsi
	syscall
	test %rax, %rax
	jnz fail1
	movb $0x41, %fs:0
	movzbq %fs:0, %rax
	cmp $0x41, %rax
	jne fail1

	# uname: sysname "Linux", machine "x86_64" at +260.
	mov $63, %rax
	lea utsbuf(%rip), %rdi
	syscall
	test %rax, %rax
	jnz fail2
	cmpb $'L', utsbuf(%rip)
	jne fail2
	cmpb $'x', utsbuf+260(%rip)
	jne fail2

	# brk: query, grow by a page pair, write into the new break.
	mov $12, %rax
	xor %rdi, %rdi
	syscall
	test %rax, %rax
	jz fail3
	mov %rax, %rbx
	lea 8192(%rax), %rdi
	mov $12, %rax
	syscall
	cmp %rdi, %rax
	jne fail3
	movb $0x42, (%rbx)
	cmpb $0x42, (%rbx)
	jne fail3

	# clock_gettime(CLOCK_REALTIME=0): nsec must be in range.
	mov $229, %rax
	xor %rdi, %rdi
	lea tsbuf(%rip), %rsi
	syscall
	test %rax, %rax
	jnz fail4
	mov tsbuf+8(%rip), %rax
	cmp $1000000000, %rax
	jae fail4

	# mmap(NULL, 4096, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0)
	mov $9, %rax
	xor %rdi, %rdi
	mov $4096, %rsi
	mov $3, %rdx
	mov $0x22, %r10
	mov $-1, %r8
	xor %r9, %r9
	syscall
	movabs $0xFFFFFFFFFFFFF000, %rcx
	cmp %rcx, %rax
	ja fail5
	movb $0x43, (%rax)
	cmpb $0x43, (%rax)
	jne fail5

	# getpid must be nonzero.
	mov $39, %rax
	syscall
	test %rax, %rax
	jz fail6

	# pipe(pipefd) must return 0 (not -ENOSYS).
	mov $22, %rax
	lea pipefd(%rip), %rdi
	syscall
	cmp $-38, %rax
	je fail9x
	cmp $0, %rax
	jne fail9k

	# write(pipefd[1], "AB", 2) must return 2.
	mov $1, %rax
	mov pipefd+4(%rip), %edi
	lea pmsg(%rip), %rsi
	mov $2, %rdx
	syscall
	cmp $2, %rax
	jne fail9w

	# poll(pipefd[0], POLLIN, 0) must return 1 (data available).
	mov pipefd(%rip), %eax
	mov %eax, ppollfd(%rip)
	movw $1, ppollfd+4(%rip)
	mov $7, %rax
	lea ppollfd(%rip), %rdi
	mov $1, %rsi
	mov $0, %rdx
	syscall
	cmp $1, %rax
	jne fail9n

	# read(pipefd[0], pbuf, 2) must return 2 and read "AB".
	mov $0, %rax
	mov pipefd(%rip), %edi
	lea pbuf(%rip), %rsi
	mov $2, %rdx
	syscall
	cmp $2, %rax
	jne fail9r
	cmpw $0x4241, pbuf(%rip)   # "AB" little-endian
	jne fail9r

	# close(pipefd[0]) and close(pipefd[1]) must return 0.
	mov $3, %rax
	mov pipefd(%rip), %edi
	syscall
	test %rax, %rax
	jnz fail9k
	mov $3, %rax
	mov pipefd+4(%rip), %edi
	syscall
	test %rax, %rax
	jnz fail9k

	# stat("/tuxhello", buf): mode type bits S_IFREG, nonzero size.
	mov $4, %rax
	lea pathstr(%rip), %rdi
	lea statbuf(%rip), %rsi
	syscall
	test %rax, %rax
	jnz fail7
	mov statbuf+24(%rip), %eax
	and $0xF000, %eax
	cmp $0x8000, %eax
	jne fail7
	mov statbuf+48(%rip), %rax
	test %rax, %rax
	jz fail7

	# newfstatat(AT_FDCWD, "/tuxhello", buf, 0) must also succeed.
	mov $262, %rax
	mov $-100, %rdi
	lea pathstr(%rip), %rsi
	lea statbuf(%rip), %rdx
	xor %r10, %r10
	syscall
	test %rax, %rax
	jnz fail7

	# openat(AT_FDCWD, "/tuxhello", O_RDONLY) must return fd >= 3.
	mov $257, %rax
	mov $-100, %rdi
	lea pathstr(%rip), %rsi
	xor %rdx, %rdx
	syscall
	cmp $3, %rax
	jb fail8
	mov %rax, %rbx

	# read(fd, readbuf, 64) must return > 0.
	mov $0, %rax
	mov %rbx, %rdi
	lea readbuf(%rip), %rsi
	mov $64, %rdx
	syscall
	test %rax, %rax
	jle fail8

	# lseek(fd, 0, SEEK_SET) must return 0.
	mov $8, %rax
	mov %rbx, %rdi
	xor %rsi, %rsi
	xor %rdx, %rdx
	syscall
	test %rax, %rax
	jnz fail8

	# read(fd, readbuf, 64) again must return > 0 (re-read from start).
	mov $0, %rax
	mov %rbx, %rdi
	lea readbuf(%rip), %rsi
	mov $64, %rdx
	syscall
	test %rax, %rax
	jle fail8

	# close(fd) must return 0.
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail8

	# Reopen /tuxhello for dup tests.
	mov $257, %rax
	mov $-100, %rdi
	lea pathstr(%rip), %rsi
	xor %rdx, %rdx
	syscall
	cmp $3, %rax
	jb fail8
	mov %rax, %rbx

	# dup(fd) must return a new fd >= 3. Save in r8 (syscall preserves r8-r11).
	mov $32, %rax
	mov %rbx, %rdi
	syscall
	cmp $3, %rax
	jb fail9a
	mov %rax, %r8

	# fcntl(newfd, F_GETFL=3) must return flags.
	mov $72, %rax
	mov %r8, %rdi
	mov $3, %rsi
	syscall
	test %rax, %rax
	jl fail9b

	# fcntl(newfd, F_SETFL=4, O_APPEND=0x400) must return 0.
	mov $72, %rax
	mov %r8, %rdi
	mov $4, %rsi
	mov $0x400, %rdx
	syscall
	test %rax, %rax
	jl fail9c

	# ioctl(fd, FIONREAD=0x541B) must return 0.
	mov $16, %rax
	mov %rbx, %rdi
	mov $0x541B, %rsi
	lea iocbuf(%rip), %rdx
	syscall
	test %rax, %rax
	jl fail9d

	# llseek(fd, 0, SEEK_SET=0) must return 0.
	mov $140, %rax
	mov %rbx, %rdi
	xor %rsi, %rsi
	xor %rdx, %rdx
	mov $0, %r10
	syscall
	test %rax, %rax
	jnz fail9e

	# sync() must return 0.
	mov $162, %rax
	syscall
	test %rax, %rax
	jnz fail9f

	# statfs("/tuxhello", buf) must return 0.
	mov $167, %rax
	lea pathstr(%rip), %rdi
	lea statfsbuf(%rip), %rsi
	syscall
	test %rax, %rax
	jnz fail9g

	# close(newfd) must return 0.
	mov $3, %rax
	mov %r8, %rdi
	syscall
	test %rax, %rax
	jnz fail9h

	# close(fd) must return 0.
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9i

	# socket(AF_INET=2, SOCK_STREAM=1, 0) must return fd >= 3.
	mov $41, %rax
	mov $2, %rdi
	mov $1, %rsi
	xor %rdx, %rdx
	syscall
	cmp $3, %rax
	jb fail9j
	mov %rax, %rbx

	# bind(fd, sockaddr_in, 16) must return 0.
	mov $49, %rax
	mov %rbx, %rdi
	lea sockaddr(%rip), %rsi
	mov $16, %rdx
	syscall
	test %rax, %rax
	jnz fail9j

	# close(socket fd) must return 0.
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9j

	# openat(AT_FDCWD, "/tuxcreated", O_WRONLY|O_CREAT=65, 0644) must return fd >= 3.
	mov $257, %rax
	mov $-100, %rdi
	lea createdpath(%rip), %rsi
	mov $65, %rdx
	mov $420, %r10
	syscall
	cmp $3, %rax
	jb fail9l
	mov %rax, %rbx

	# write(fd, "DATA", 4) must return 4.
	mov $1, %rax
	mov %rbx, %rdi
	lea createdata(%rip), %rsi
	mov $4, %rdx
	syscall
	cmp $4, %rax
	jne fail9l

	# close(fd) must return 0.
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9l

	# openat(O_WRONLY|O_CREAT|O_EXCL=193) on the existing file must return -EEXIST (-17).
	mov $257, %rax
	mov $-100, %rdi
	lea createdpath(%rip), %rsi
	mov $193, %rdx
	mov $420, %r10
	syscall
	cmp $-17, %rax
	jne fail9l

	# openat(O_RDONLY) reopens it; read must return 4 and "DATA".
	mov $257, %rax
	mov $-100, %rdi
	lea createdpath(%rip), %rsi
	xor %rdx, %rdx
	syscall
	cmp $3, %rax
	jb fail9l
	mov %rax, %rbx
	mov $0, %rax
	mov %rbx, %rdi
	lea readbuf(%rip), %rsi
	mov $64, %rdx
	syscall
	cmp $4, %rax
	jne fail9l
	mov readbuf(%rip), %eax
	cmp $0x41544144, %eax
	jne fail9l
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9l

	# openat(O_WRONLY|O_TRUNC=513) empties it; a read then returns 0 (EOF).
	mov $257, %rax
	mov $-100, %rdi
	lea createdpath(%rip), %rsi
	mov $513, %rdx
	syscall
	cmp $3, %rax
	jb fail9m
	mov %rax, %rbx
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9m
	mov $257, %rax
	mov $-100, %rdi
	lea createdpath(%rip), %rsi
	xor %rdx, %rdx
	syscall
	cmp $3, %rax
	jb fail9m
	mov %rax, %rbx
	mov $0, %rax
	mov %rbx, %rdi
	lea readbuf(%rip), %rsi
	mov $64, %rdx
	syscall
	test %rax, %rax
	jnz fail9m
	mov $3, %rax
	mov %rbx, %rdi
	syscall
	test %rax, %rax
	jnz fail9m

	# mkdir("/tuxdir", 0755) must return 0; a second one -EEXIST (-17).
	mov $83, %rax
	lea createdir(%rip), %rdi
	mov $493, %rsi
	syscall
	test %rax, %rax
	jnz fail9o
	mov $83, %rax
	lea createdir(%rip), %rdi
	mov $493, %rsi
	syscall
	cmp $-17, %rax
	jne fail9o

	# mkdirat(AT_FDCWD, "/tuxdir2", 0755) must return 0.
	mov $258, %rax
	mov $-100, %rdi
	lea createdir2(%rip), %rsi
	mov $493, %rdx
	syscall
	test %rax, %rax
	jnz fail9p

	# unlink("/tuxcreated") must return 0; a second one -ENOENT (-2).
	mov $87, %rax
	lea createdpath(%rip), %rdi
	syscall
	test %rax, %rax
	jnz fail9p
	mov $87, %rax
	lea createdpath(%rip), %rdi
	syscall
	cmp $-2, %rax
	jne fail9p

	# unlinkat(AT_FDCWD, "/tuxdir2", AT_REMOVEDIR=0x200) must return 0.
	mov $265, %rax
	mov $-100, %rdi
	lea createdir2(%rip), %rsi
	mov $0x200, %rdx
	syscall
	test %rax, %rax
	jnz fail9p

	# rmdir("/tuxdir") must return 0.
	mov $84, %rax
	lea createdir(%rip), %rdi
	syscall
	test %rax, %rax
	jnz fail9p

	# openat(AT_FDCWD, "/nonexistent", O_RDONLY) must return -ENOENT (-2).
	mov $257, %rax
	mov $-100, %rdi
	lea badpath(%rip), %rsi
	xor %rdx, %rdx
	syscall
	cmp $-2, %rax
	jne fail8

	# write(1, okmsg, len); exit_group(0).
	mov $1, %rax
	mov $1, %rdi
	lea okmsg(%rip), %rsi
	mov $oklen, %rdx
	syscall
	mov $231, %rax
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
	jmp failout
fail9a:
	lea failmsg9a(%rip), %rsi
	jmp failout
fail9b:
	lea failmsg9b(%rip), %rsi
	jmp failout
fail9c:
	lea failmsg9c(%rip), %rsi
	jmp failout
fail9d:
	lea failmsg9d(%rip), %rsi
	jmp failout
fail9e:
	lea failmsg9e(%rip), %rsi
	jmp failout
fail9f:
	lea failmsg9f(%rip), %rsi
	jmp failout
fail9g:
	lea failmsg9g(%rip), %rsi
	jmp failout
fail9h:
	lea failmsg9h(%rip), %rsi
	jmp failout
fail9i:
	lea failmsg9i(%rip), %rsi
	jmp failout
fail9j:
	lea failmsg9j(%rip), %rsi
fail9k:
	lea failmsg9k(%rip), %rsi
	jmp failout
fail9l:
	lea failmsg9l(%rip), %rsi
	jmp failout
fail9m:
	lea failmsg9m(%rip), %rsi
	jmp failout
fail9o:
	lea failmsg9o(%rip), %rsi
	jmp failout
fail9p:
	lea failmsg9p(%rip), %rsi
	jmp failout
fail9n:
	lea failmsg9n(%rip), %rsi
	jmp failout
fail9r:
	lea failmsg9r(%rip), %rsi
	jmp failout
fail9w:
	lea failmsg9w(%rip), %rsi
	jmp failout
fail9x:
	lea failmsg9x(%rip), %rsi
	jmp failout
failout:
	mov $1, %rax
	mov $1, %rdi
	mov $9, %rdx
	syscall
	mov $231, %rax
	mov $1, %rdi
	syscall

	.section .rodata
okmsg:
	.ascii "TUXBUN_OK\n"
	.set oklen, . - okmsg
failmsg1:
	.ascii "FAIL1_FS\n"
failmsg2:
	.ascii "FAIL2_UN\n"
failmsg3:
	.ascii "FAIL3_BR\n"
failmsg4:
	.ascii "FAIL4_CL\n"
failmsg5:
	.ascii "FAIL5_MM\n"
failmsg6:
	.ascii "FAIL6_PI\n"
failmsg7:
	.ascii "FAIL7_ST\n"
failmsg9k:
	.ascii "FAIL9K_PI\n"
failmsg9w:
	.ascii "FAIL9W_WR\n"
failmsg9n:
	.ascii "FAIL9N_PO\n"
failmsg9r:
	.ascii "FAIL9R_RD\n"
failmsg9x:
	.ascii "FAIL9X_NS\n"
pmsg:
	.ascii "AB"
failmsg8:
	.ascii "FAIL8_FD\n"
failmsg9:
	.ascii "FAIL9_NX\n"
failmsg9a:
	.ascii "FAIL9A_DP\n"
failmsg9b:
	.ascii "FAIL9B_F1\n"
failmsg9c:
	.ascii "FAIL9C_F2\n"
failmsg9d:
	.ascii "FAIL9D_IO\n"
failmsg9e:
	.ascii "FAIL9E_LK\n"
failmsg9f:
	.ascii "FAIL9F_SY\n"
failmsg9g:
	.ascii "FAIL9G_SF\n"
failmsg9h:
	.ascii "FAIL9H_C1\n"
failmsg9i:
	.ascii "FAIL9I_C2\n"
failmsg9j:
	.ascii "FAIL9J_SK\n"
failmsg9l:
	.ascii "FAIL9L_CR\n"
failmsg9m:
	.ascii "FAIL9M_TR\n"
failmsg9o:
	.ascii "FAIL9O_MK\n"
failmsg9p:
	.ascii "FAIL9P_RM\n"
createdpath:
	.asciz "/tuxcreated"
createdata:
	.ascii "DATA"
createdir:
	.asciz "/tuxdir"
createdir2:
	.asciz "/tuxdir2"
pathstr:
	.asciz "/tuxhello"
badpath:
	.asciz "/nonexistent"
sockaddr:
	.word 2        # sin_family = AF_INET
	.word 0x5000   # sin_port = 80 (network order, stored LE)
	.long 0        # sin_addr = 0.0.0.0
	.zero 8        # sin_zero

	.section .bss
	.align 16
tlsbuf:
	.skip 64
	.align 8
utsbuf:
	.skip 512
tsbuf:
	.skip 16
statbuf:
	.skip 144
readbuf:
	.skip 64
iocbuf:
	.skip 4
statfsbuf:
	.skip 96
pipefd:
	.zero 8
ppollfd:
	.zero 8
pbuf:
	.zero 2
