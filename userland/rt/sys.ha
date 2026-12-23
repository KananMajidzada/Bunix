type shdr = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

@symbol("rt.sys_exit") fn sys_exit(code: u64) never;
@symbol("rt.sys_write") fn sys_write(ptr: uintptr, n: size) u64;
@symbol("rt.sys_read") fn sys_read(
	pptr: uintptr,
	plen: size,
	dptr: uintptr,
	dlen: size,
) u64;
@symbol("rt.sys_alloc") fn sys_alloc(pages: u64) uintptr;
@symbol("rt.sys_writefile") fn sys_writefile(
	pptr: uintptr,
	plen: size,
	dptr: uintptr,
	dlen: size,
) u64;
@symbol("rt.sys_readchr") fn sys_readchr() u64;
@symbol("rt.sys_yield") fn sys_yield() u64;
@symbol("rt.sys_create") fn sys_create(pptr: uintptr, plen: size, isdir: u64) u64;
@symbol("rt.sys_remove") fn sys_remove(pptr: uintptr, plen: size) u64;
@symbol("rt.sys_readdir") fn sys_readdir(pptr: uintptr, plen: size, dptr: uintptr, dlen: size) u64;
@symbol("rt.sys_halt") fn sys_halt() never;
@symbol("rt.sys_reboot") fn sys_reboot() never;
@symbol("rt.sys_sync") fn sys_sync() u64;
@symbol("rt.sys_spawn") fn sys_spawn(pptr: uintptr, plen: size) u64;
@symbol("rt.sys_spawn_shared") fn sys_spawn_shared(pptr: uintptr, plen: size) u64;
@symbol("rt.sys_alive") fn sys_alive(id: u64) u64;
@symbol("rt.sys_fresh") fn sys_fresh() u64;
@symbol("rt.sys_stat") fn sys_stat(pptr: uintptr, plen: size, sizeptr: uintptr, modeptr: uintptr, timeptr: uintptr, mdptr: uintptr) u64;
@symbol("rt.sys_screen") fn sys_screen(rowsp: uintptr, colsp: uintptr) u64;
@symbol("rt.sys_chdir") fn sys_chdir(pptr: uintptr, plen: size) u64;
@symbol("rt.sys_pwd") fn sys_pwd(dptr: uintptr, dlen: size) u64;
@symbol("rt.sys_ps") fn sys_ps(dptr: uintptr, dlen: size) u64;
@symbol("rt.sys_kill") fn sys_kill(id: u64) u64;
@symbol("rt.sys_kill2") fn sys_kill2(id: u64, sig: u64) u64;
@symbol("rt.sys_status") fn sys_status(id: u64) u64;
@symbol("rt.sys_sigpend") fn sys_sigpend() u64;
@symbol("rt.sys_peekin") fn sys_peekin() u64;
@symbol("rt.sys_symlink") fn sys_symlink(pptr: uintptr, plen: size, tptr: uintptr, tlen: size) u64;
@symbol("rt.sys_chmod") fn sys_chmod(pptr: uintptr, plen: size, mode: u64) u64;
@symbol("rt.sys_chown") fn sys_chown(pptr: uintptr, plen: size, uid: u64) u64;
@symbol("rt.sys_getpid") fn sys_getpid() u64;
@symbol("rt.sys_setfg") fn sys_setfg(v: u64) u64;
@symbol("rt.sys_sleep") fn sys_sleep(ms: u64, remptr: uintptr) u64;
@symbol("rt.sys_alarm") fn sys_alarm(secs: u64) u64;
@symbol("rt.sys_socket") fn sys_socket(kind: u64) u64;
@symbol("rt.sys_bind") fn sys_bind(sock: u64, ip: u32, port: u64) u64;
@symbol("rt.sys_listen") fn sys_listen(sock: u64, backlog: u64) u64;
@symbol("rt.sys_accept") fn sys_accept(sock: u64) u64;
@symbol("rt.sys_connect") fn sys_connect(sock: u64, ip: u32, port: u64) u64;
@symbol("rt.sys_sendto") fn sys_sendto(sock: u64, ptr: uintptr, nbytes: size, ip: u32, port: u64) i64;
@symbol("rt.sys_recvfrom") fn sys_recvfrom(sock: u64, ptr: uintptr, nbytes: size, ipptr: uintptr, portptr: uintptr) i64;
@symbol("rt.sys_sockclose") fn sys_sockclose(sock: u64) u64;
@symbol("rt.sys_shutdown") fn sys_shutdown(sock: u64, how: u64) u64;
@symbol("rt.sys_pollnet") fn sys_pollnet(sock: u64, writable: u64) u64;
@symbol("rt.sys_netinfo") fn sys_netinfo(ptr: uintptr, nbytes: size) u64;
@symbol("rt.sys_netset") fn sys_netset(ip: u32, mask: u32, gw: u32, dns: u32) u64;
@symbol("rt.sys_getrandom") fn sys_getrandom(buf: uintptr, n: size) i64;
@symbol("rt.sys_readat") fn sys_readat(pptr: uintptr, plen: size, dptr: uintptr, dlen: size, off: u64) u64;
@symbol("rt.sys_writeat") fn sys_writeat(pptr: uintptr, plen: size, dptr: uintptr, dlen: size, off: u64) u64;
@symbol("rt.sys_appendfile") fn sys_append(
	pptr: uintptr,
	plen: size,
	dptr: uintptr,
	dlen: size,
) u64;
@symbol("rt.sys_redirect") fn sys_redirect(pptr: uintptr, plen: size, mode: u64) u64;
@symbol("rt.sys_panic") fn sys_panic(magic: u64) u64;
@symbol("rt.sys_fault") fn sys_fault(magic: u64) u64;
@symbol("rt.sys_millis") fn sys_millis() u64;
@symbol("rt.sys_surface_new") fn sys_surface_new(w: size, h: size) u64;
@symbol("rt.sys_surface_map") fn sys_surface_map(id: size) uintptr;
@symbol("rt.sys_surface_release") fn sys_surface_release(id: size) u64;
@symbol("rt.sys_wait") fn sys_wait(ses: u64, gen: u64, timeout: u64) u64;
@symbol("rt.sys_bell") fn sys_bell(pptr: uintptr, plen: size, ses: u64) u64;
@symbol("rt.sys_sessions") fn sys_sessions(dptr: uintptr, dlen: size) u64;

// The two ways to try the panic screen, for when you want to see it. A wrong
// word is ignored by the kernel, so a program cannot stop the machine by a
// stray call.
def PANIC_MAGIC: u64 = 0x42554E49;

export fn test_panic() u64 = sys_panic(PANIC_MAGIC);
export fn test_fault() u64 = sys_fault(PANIC_MAGIC);
export fn millis() u64 = sys_millis();

// Shared drawing surfaces. A compositor makes one, maps it, and passes the id
// to the program that draws; both sides then write and read the same frames.
export fn surface_new(w: size, h: size) u64 = sys_surface_new(w, h);
export fn surface_map(id: size) uintptr = sys_surface_map(id);
export fn surface_release(id: size) bool = sys_surface_release(id) != 0;

// Tagged session records and their doorbells. A wait returns the generation it
// woke on, or ~0 if the time ran out or the session number was not one the
// kernel knows.
export fn wait(ses: u64, gen: u64, timeout: u64) u64 =
	sys_wait(ses, gen, timeout);

export fn bell(ses: u64, tag: str) u64 = {
	const t = *(&tag: *shdr);
	return sys_bell(t.data, t.length, ses);
};

export fn sessions(dest: []u8) size = {
	const d = *(&dest: *shdr);
	return sys_sessions(d.data, d.length): size;
};

@symbol("rt.arg_ptr") let arg_ptr: u64;
@symbol("rt.arg_len") let arg_len: u64;

export fn arg() str = {
	let h = shdr {
		data = arg_ptr: uintptr,
		length = arg_len: size,
		capacity = arg_len: size,
	};
	return *(&h: *str);
};

export fn write(buf: []u8) void = {
	const h = *(&buf: *shdr);
	sys_write(h.data, h.length);
};

export fn print(s: str) void = {
	write(*(&s: *[]u8));
};

export fn println(s: str) void = {
	print(s);
	print("\n");
};

export fn printnum(n: u64) void = {
	let buf: [20]u8 = [0...];
	let i = len(buf);
	if (n == 0) {
		i -= 1;
		buf[i] = '0': u8;
	} else {
		let v = n;
		for (v > 0) {
			i -= 1;
			buf[i] = ((v % 10): u8) + ('0': u8);
			v /= 10;
		};
	};
	write(buf[i..]);
};

export fn exit() never = sys_exit(0);

export fn exit_with(code: u64) never = sys_exit(code);

export fn page_alloc(pages: u64) uintptr = sys_alloc(pages);

export fn putc(ch: u8) void = {
	let b: [1]u8 = [ch];
	write(b[..]);
};

export fn getchar() u8 = {
	for (true) {
		const c = sys_readchr();
		if (c != 0) {
			return (c & 0xFF): u8;
		};
		_ = sys_yield();
	};
};

// One byte if one is waiting, else zero.
export fn readchr() u8 = (sys_readchr() & 0xFF): u8;

// True once when a new window was opened and wants its prompt.
export fn fresh() bool = sys_fresh() != 0;

export fn readfile(path: str, dest: []u8) size = {
	const p = *(&path: *shdr);
	const d = *(&dest: *shdr);
	return sys_read(p.data, p.length, d.data, d.length): size;
};

// Fill buf with n secure random bytes. False when the kernel CSPRNG is
// unavailable or the request fails.
export fn getrandom(buf: []u8, n: size) bool = {
	if (n > len(buf)) {
		return false;
	};
	if (n == 0) {
		return sys_getrandom(0, 0) == 0;
	};
	const b = *(&buf: *shdr);
	return sys_getrandom(b.data, n) == n: i64;
};

// Scratch for the size syscall: bytes at 0, kind at 8, time at 16 and
// mode at 24. A package-level buffer, since the call needs their addresses.
let statbuf: [32]u8 = [0...];

fn stat_of(path: str, bytes: *u64, kind: *u32) bool = {
	const p = *(&path: *shdr);
	statbuf[0] = 0;
	statbuf[8] = 0;
	if (sys_stat(p.data, p.length, &statbuf[0]: uintptr, &statbuf[8]: uintptr, &statbuf[16]: uintptr, &statbuf[24]: uintptr) == 0) {
		return false;
	};
	*bytes = *((&statbuf[0]: uintptr): *u64);
	*kind = *((&statbuf[8]: uintptr): *u32);
	return true;
};

// Size, kind, modification time and mode (permissions low, owner above).
export fn statx(path: str, bytes: *u64, kind: *u32, mtime: *u64, mode: *u32) bool = {
	const p = *(&path: *shdr);
	if (sys_stat(p.data, p.length, &statbuf[0]: uintptr, &statbuf[8]: uintptr, &statbuf[16]: uintptr, &statbuf[24]: uintptr) == 0) {
		return false;
	};
	*bytes = *((&statbuf[0]: uintptr): *u64);
	*kind = *((&statbuf[8]: uintptr): *u32);
	*mtime = *((&statbuf[16]: uintptr): *u64);
	*mode = *((&statbuf[24]: uintptr): *u32);
	return true;
};

// Whether a path names something that is there. The size syscall answers
// without moving any bytes, which a one-byte read could not: it cannot tell an
// empty file from a name that is not there.
@symbol("rt.sys_samefile") fn sys_samefile(a: uintptr, an: size, b: uintptr, bn: size) u64;

export fn samefile(a: str, b: str) bool = {
	const x = *(&a: *shdr);
	const y = *(&b: *shdr);
	return sys_samefile(x.data, x.length, y.data, y.length) != 0;
};

@symbol("rt.sys_rename") fn sys_rename(a: uintptr, an: size, b: uintptr, bn: size) u64;

export fn rename(from: str, to: str) bool = {
	const x = *(&from: *shdr);
	const y = *(&to: *shdr);
	return sys_rename(x.data, x.length, y.data, y.length) != 0;
};

export fn exists(path: str) bool = {
	let n: u64 = 0;
	let k: u32 = 0;
	return stat_of(path, &n, &k);
};

// The size of a file in bytes, or zero when there is nothing at that path.
export fn filesize(path: str) u64 = {
	let n: u64 = 0;
	let k: u32 = 0;
	if (!stat_of(path, &n, &k)) {
		return 0;
	};
	return n;
};

// Whether a path names a directory. The size call answers with the kind
// alongside the length, so this costs no more than asking for the size did.
export fn isdir(path: str) bool = {
	let n: u64 = 0;
	let k: u32 = 0;
	if (!stat_of(path, &n, &k)) {
		return false;
	};
	return k != 0;
};

// Moves the process into a directory. A relative path is from where it
// already is.
export fn chdir(path: str) bool = {
	const p = *(&path: *shdr);
	return sys_chdir(p.data, p.length) != 0;
};

// The processes that are running, one per line. The number of the process
// comes first, and then the command it was started with.
let psbuf: [4096]u8 = [0...];

export fn ps() []u8 = {
	const n = sys_ps(&psbuf[0]: uintptr, len(psbuf));
	return psbuf[..n];
};

// Stops a process.
export fn kill(id: u64) bool = {
	return sys_kill(id) != 0;
};

// Queues a signal for a process; its own shim delivers it.
export fn sigsend(id: u64, sig: u64) bool = {
	return sys_kill2(id, sig) != 0;
};

// This process's id.
export fn mypid() u64 = sys_getpid();

// Hands the keyboard to a pid, or back to the shell with ~0.
export fn setfg(v: u64) bool = sys_setfg(v) != 0;

// The exit code of a finished process, or ~0 while it still runs.
export fn status(id: u64) u64 = sys_status(id);

// The signals queued for this process, collected and cleared.
export fn sigpending() u64 = sys_sigpend();

// Sleeps ms millis in the kernel. Returns 0 when the time is up, 1 when
// a signal woke it early (remaining millis go to rem when given).
export fn sleep_ms_rem(ms: u64, rem: *u64) u64 = sys_sleep(ms, rem: uintptr);

export fn sleep_ms(ms: u64) u64 = {
	if (ms == 0) {
		cop();
		return 0;
	};
	return sys_sleep(ms, 0);
};

// Waits until a signal arrives, then returns 1.
export fn pause() u64 = sys_sleep(0, 0);

// Sets an alarm due in secs seconds; returns the old alarm's seconds left.
export fn alarm(secs: u64) u64 = sys_alarm(secs);

// Sockets. Kinds: 1 stream, 2 datagram, 3 raw icmp.
export fn socket_new(kind: u64) i64 = {
	const r = sys_socket(kind);
	if (r == ~0u64) {
		return -1;
	};
	return r: i64;
};

export fn sock_bind(s: i64, ip: u32, port: u64) bool =
	sys_bind(s: u64, ip, port) != 0;

export fn sock_listen(s: i64, backlog: u64) bool =
	sys_listen(s: u64, backlog) != 0;

export fn sock_accept(s: i64) i64 = {
	const r = sys_accept(s: u64);
	if (r == ~0u64) {
		return -1;
	};
	return r: i64;
};

export fn sock_connect(s: i64, ip: u32, port: u64) bool =
	sys_connect(s: u64, ip, port) != 0;

export fn sock_sendto(s: i64, data: []u8, ip: u32, port: u64) i64 = {
	const d = *(&data: *shdr);
	return sys_sendto(s: u64, d.data, d.length, ip, port);
};

export def ABI: u64 = 1;

export def SOCK_AGAIN: i64 = -1;
export def SOCK_DEAD: i64 = -2;

export fn sock_recvfrom(s: i64, buf: []u8, ip_out: *u32, port_out: *u16) i64 = {
	const d = *(&buf: *shdr);
	return sys_recvfrom(s: u64, d.data, d.length,
		ip_out: uintptr, port_out: uintptr);
};

export fn sock_close(s: i64) bool = sys_sockclose(s: u64) != 0;

export fn sock_shutdown(s: i64, how: u64) bool = sys_shutdown(s: u64, how) != 0;

export fn sock_poll(s: i64, writable: bool) bool = {
	const w: u64 = if (writable) 1 else 0;
	return sys_pollnet(s: u64, w) != 0;
};

export fn netinfo(buf: []u8) size = {
	const d = *(&buf: *shdr);
	return sys_netinfo(d.data, d.length): size;
};

export fn netset(ip: u32, mask: u32, gw: u32, dns: u32) void = {
	_ = sys_netset(ip, mask, gw, dns);
};

// The next input byte queued for whoever owns the keyboard, or zero.
export fn peekchr() u8 = (sys_peekin() & 0xFF): u8;

export fn symlink(target: str, path: str) bool = {
	const t = *(&target: *shdr);
	const p = *(&path: *shdr);
	return sys_symlink(p.data, p.length, t.data, t.length) != 0;
};

export fn chmod(path: str, mode: u64) bool = {
	const p = *(&path: *shdr);
	return sys_chmod(p.data, p.length, mode) != 0;
};

export fn chown(path: str, uid: u64) bool = {
	const p = *(&path: *shdr);
	return sys_chown(p.data, p.length, uid) != 0;
};

export fn readat(path: str, off: u64, dest: []u8) size = {
	const p = *(&path: *shdr);
	const d = *(&dest: *shdr);
	return sys_readat(p.data, p.length, d.data, d.length, off): size;
};

// Writes to a file at an offset.
export fn writeat(path: str, data: []u8, off: u64) size = {
	const p = *(&path: *shdr);
	const d = *(&data: *shdr);
	return sys_writeat(p.data, p.length, d.data, d.length, off): size;
};

export fn appendto(path: str, data: []u8) size = {
	const p = *(&path: *shdr);
	const d = *(&data: *shdr);
	return sys_append(p.data, p.length, d.data, d.length): size;
};

// Sends the output of this process to a file instead of the screen, or back
// to the screen when the path is empty. The file is emptied first when the
// add flag is not set.
export fn redirect(path: str, add: bool) bool = {
	const p = *(&path: *shdr);
	const mode = if (add) 2 else 1;
	return sys_redirect(p.data, p.length, mode: u64) != 0;
};

// Where the process is, as an absolute path.
let cwdb: [512]u8 = [0...];

export fn getcwd() str = {
	const n = sys_pwd(&cwdb[0]: uintptr, len(cwdb));
	return *(&cwdb[..n]: *str);
};

// The console size in rows and columns. The kernel's text console interprets
// the escape sequences an editor draws with, so a program can lay itself out to
// fit whatever screen there is.
let screenbuf: [8]u8 = [0...];

fn screen() bool = {
	screenbuf[0] = 0;
	screenbuf[4] = 0;
	return sys_screen(&screenbuf[0]: uintptr, &screenbuf[4]: uintptr) != 0;
};

export fn screen_rows() u64 = {
	if (!screen()) {
		return 25;
	};
	return *((&screenbuf[0]: uintptr): *u32): u64;
};

export fn screen_cols() u64 = {
	if (!screen()) {
		return 80;
	};
	return *((&screenbuf[4]: uintptr): *u32): u64;
};

export fn writefile(path: str, data: []u8) size = {
	const p = *(&path: *shdr);
	const d = *(&data: *shdr);
	return sys_writefile(p.data, p.length, d.data, d.length): size;
};

export fn mkdir(path: str) bool = {
	const p = *(&path: *shdr);
	return sys_create(p.data, p.length, 1) != 0;
};

export fn create(path: str) bool = {
	const p = *(&path: *shdr);
	return sys_create(p.data, p.length, 0) != 0;
};

export fn remove(path: str) bool = {
	const p = *(&path: *shdr);
	return sys_remove(p.data, p.length) != 0;
};

export fn readdir(path: str, dest: []u8) size = {
	const p = *(&path: *shdr);
	const d = *(&dest: *shdr);
	return sys_readdir(p.data, p.length, d.data, d.length): size;
};

export fn haltsys() never = sys_halt();
export fn reboot() never = sys_reboot();
export fn sync() bool = sys_sync() != 0;

export fn spawn(path: str) u64 = {
	const p = *(&path: *shdr);
	return sys_spawn(p.data, p.length);
};

// Starts a program that shares this process's namespace.
export fn spawn_shared(path: str) u64 = {
	const p = *(&path: *shdr);
	return sys_spawn_shared(p.data, p.length);
};

export fn alive(id: u64) bool = {
	return sys_alive(id) != 0;
};

export fn cop() void = {
	_ = sys_yield();
};
