.text

.global rt.sys_exit
rt.sys_exit:
	movq $0, %rax
	int $0x80
1:	jmp 1b

.global rt.sys_write
rt.sys_write:
	movq $1, %rax
	int $0x80
	ret

.global rt.sys_read
rt.sys_read:
	movq $2, %rax
	int $0x80
	ret

.global rt.sys_alloc
rt.sys_alloc:
	movq $3, %rax
	int $0x80
	ret

.global rt.sys_writefile
rt.sys_writefile:
	movq $4, %rax
	int $0x80
	ret

.global rt.sys_appendfile
rt.sys_appendfile:
	movq $15, %rax
	int $0x80
	ret

.global rt.sys_readchr
rt.sys_readchr:
	movq $5, %rax
	int $0x80
	ret

.global rt.sys_yield
rt.sys_yield:
	movq $6, %rax
	int $0x80
	ret

.global rt.sys_create
rt.sys_create:
	movq $7, %rax
	int $0x80
	ret

.global rt.sys_remove
rt.sys_remove:
	movq $8, %rax
	int $0x80
	ret

.global rt.sys_readdir
rt.sys_readdir:
	movq $9, %rax
	int $0x80
	ret

.global rt.sys_halt
rt.sys_halt:
	movq $10, %rax
	int $0x80
1:	jmp 1b

.global rt.sys_reboot
rt.sys_reboot:
	movq $35, %rax
	int $0x80
1:	jmp 1b

.global rt.sys_sync
rt.sys_sync:
	movq $36, %rax
	int $0x80
	ret

.global rt.sys_spawn
rt.sys_spawn:
	movq $11, %rax
	int $0x80
	ret

.global rt.sys_spawn_shared
rt.sys_spawn_shared:
	movq $14, %rax
	int $0x80
	ret

.global rt.sys_alive
rt.sys_alive:
	movq $12, %rax
	int $0x80
	ret

.global rt.sys_fresh
rt.sys_fresh:
	movq $13, %rax
	int $0x80
	ret

.global rt.sys_stat
rt.sys_stat:
	movq $16, %rax
	int $0x80
	ret

.global rt.sys_screen
rt.sys_screen:
	movq $17, %rax
	int $0x80
	ret

.global rt.sys_chdir
rt.sys_chdir:
	movq $18, %rax
	int $0x80
	ret

.global rt.sys_pwd
rt.sys_pwd:
	movq $19, %rax
	int $0x80
	ret

.global rt.sys_ps
rt.sys_ps:
	movq $20, %rax
	int $0x80
	ret

.global rt.sys_kill
rt.sys_kill:
	movq $21, %rax
	int $0x80
	ret

.global rt.sys_readat
rt.sys_readat:
	movq $22, %rax
	int $0x80
	ret

.global rt.sys_writeat
rt.sys_writeat:
	movq $23, %rax
	int $0x80
	ret

.global rt.sys_redirect
rt.sys_redirect:
	movq $24, %rax
	int $0x80
	ret

.global rt.sys_panic
rt.sys_panic:
	movq $25, %rax
	int $0x80
	ret

.global rt.sys_fault
rt.sys_fault:
	movq $26, %rax
	int $0x80
	ret

.global rt.sys_millis
rt.sys_millis:
	movq $27, %rax
	int $0x80
	ret

.global rt.sys_surface_new
rt.sys_surface_new:
	movq $28, %rax
	int $0x80
	ret

.global rt.sys_surface_map
rt.sys_surface_map:
	movq $29, %rax
	int $0x80
	ret

.global rt.sys_surface_release
rt.sys_surface_release:
	movq $30, %rax
	int $0x80
	ret

.global rt.sys_wait
rt.sys_wait:
	movq $31, %rax
	int $0x80
	ret

.global rt.sys_bell
rt.sys_bell:
	movq $32, %rax
	int $0x80
	ret

.global rt.sys_sessions
rt.sys_sessions:
	movq $33, %rax
	int $0x80
	ret

.global rt.sys_samefile
rt.sys_samefile:
	movq $34, %rax
	int $0x80
	ret

.global rt.sys_rename
rt.sys_rename:
	movq $60, %rax
	int $0x80
	ret

.global rt.sys_status
rt.sys_status:
	movq $37, %rax
	int $0x80
	ret

.global rt.sys_sigpend
rt.sys_sigpend:
	movq $38, %rax
	int $0x80
	ret

.global rt.sys_symlink
rt.sys_symlink:
	movq $39, %rax
	int $0x80
	ret

.global rt.sys_chmod
rt.sys_chmod:
	movq $40, %rax
	int $0x80
	ret

.global rt.sys_peekin
rt.sys_peekin:
	movq $41, %rax
	int $0x80
	ret

.global rt.sys_chown
rt.sys_chown:
	movq $42, %rax
	int $0x80
	ret

.global rt.sys_kill2
rt.sys_kill2:
	movq $21, %rax
	int $0x80
	ret

.global rt.sys_getpid
rt.sys_getpid:
	movq $43, %rax
	int $0x80
	ret

.global rt.sys_setfg
rt.sys_setfg:
	movq $44, %rax
	int $0x80
	ret

.global rt.sys_sleep
rt.sys_sleep:
	movq $45, %rax
	int $0x80
	testq %rsi, %rsi
	je 1f
	movq %rdx, (%rsi)
1:
	ret

.global rt.sys_alarm
rt.sys_alarm:
	movq $46, %rax
	int $0x80
	ret

.global rt.sys_socket
rt.sys_socket:
	movq $47, %rax
	int $0x80
	ret

.global rt.sys_bind
rt.sys_bind:
	movq $48, %rax
	int $0x80
	ret

.global rt.sys_listen
rt.sys_listen:
	movq $49, %rax
	int $0x80
	ret

.global rt.sys_accept
rt.sys_accept:
	movq $50, %rax
	int $0x80
	ret

.global rt.sys_connect
rt.sys_connect:
	movq $51, %rax
	int $0x80
	ret

.global rt.sys_sendto
rt.sys_sendto:
	movq $52, %rax
	int $0x80
	ret

.global rt.sys_recvfrom
rt.sys_recvfrom:
	movq $53, %rax
	int $0x80
	ret

.global rt.sys_sockclose
rt.sys_sockclose:
	movq $54, %rax
	int $0x80
	ret

.global rt.sys_shutdown
rt.sys_shutdown:
	movq $59, %rax
	int $0x80
	ret

.global rt.sys_pollnet
rt.sys_pollnet:
	movq $55, %rax
	int $0x80
	ret

.global rt.sys_netinfo
rt.sys_netinfo:
	movq $56, %rax
	int $0x80
	ret

.global rt.sys_netset
rt.sys_netset:
	movq $57, %rax
	int $0x80
	ret

.global rt.sys_getrandom
rt.sys_getrandom:
	movq $58, %rax
	int $0x80
	ret

.data
.align 8
.global rt.arg_ptr
rt.arg_ptr:
	.quad 0
.global rt.arg_len
rt.arg_len:
	.quad 0
