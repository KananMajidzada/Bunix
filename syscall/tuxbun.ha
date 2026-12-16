use architecture;
use console;
use fs;
use net;
use sched;
use sys;

// TuxBun: the Linux x86-64 syscall surface for Linux binaries. A process
// the loader tagged tuxbun enters here with Linux numbers in rax and
// arguments in rdi, rsi, rdx, r10, r8, r9. Results follow Linux: return
// values in rax, failures as negative errnos. Anything not translated
// returns -ENOSYS so runtimes disable the feature and fall back.
// File descriptors exist only for 0/1/2 so far; path-based stat works
// but open/socket/dirent translation is a later TuxBun milestone.

fn errno(e: i64) u64 = e: u64;

fn cstr(ptr: uintptr) []u8 = {
	let n = 0z;
	for (n < 4096 && *((ptr + (n: uintptr)): *u8) != 0) {
		n += 1;
	};
	return asbuf(ptr, n);
};

fn put_u64(ptr: uintptr, v: u64) void = {
	*((ptr): *u64) = v;
};

fn put_u16(ptr: uintptr, v: u16) void = {
	*((ptr): *u16) = v;
};

fn put_u32off(ptr: uintptr, off: uintptr, v: u32) void = {
	*((ptr + off): *u32) = v;
};

fn zero_bytes(ptr: uintptr, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		*((ptr + (i: uintptr)): *u8) = 0;
	};
};

fn put_field(ptr: uintptr, off: uintptr, s: []u8) void = {
	for (let i = 0z; i < len(s); i += 1) {
		*((ptr + off + (i: uintptr)): *u8) = s[i];
	};
};

fn tb_write(regs: *architecture::registers) u64 = {
	if (regs.rdi > 2) {
		return errno(-9);
	};
	// writeout wants (buffer, length); Linux write is (fd, buffer, count).
	regs.rdi = regs.rsi;
	regs.rsi = regs.rdx;
	return writeout(regs);
};

fn tb_writev(regs: *architecture::registers) u64 = {
	if (regs.rdi > 2) {
		return errno(-9);
	};
	let total = 0u64;
	let iov = regs.rsi: uintptr;
	for (let i = 0u64; i < regs.rdx; i += 1) {
		const p = *((iov + (i * 16): uintptr): *u64);
		const n = *((iov + (i * 16 + 8): uintptr): *u64);
		console::write_raw(p: uintptr, n: size);
		total += n;
	};
	return total;
};

fn tb_read(regs: *architecture::registers) u64 = {
	if (regs.rdi != 0) {
		return errno(-9);
	};
	let gotn = 0z;
	let spins = 0;
	for (let guard = 0; guard < 1 && gotn < (regs.rdx: size) && spins < 100000; guard += 1) {
		const c = sched::deliver(console::pollch());
		if (c == 0) {
			spins += 1;
			architecture::pause();
			continue;
		};
		*((regs.rsi: uintptr + (gotn: uintptr)): *u8) = c;
		gotn += 1;
	};
	return gotn: u64;
};

fn tb_mmap(regs: *architecture::registers) u64 = {
	// Only anonymous private mappings from the heap bump pool; brk uses
	// the same pool, so after a brk grow an mmap still lands above it.
	if (regs.rdi != 0 || (regs.r10 & 0x02) == 0
			|| (regs.r8: i64) != -1) {
		return errno(-22);
	};
	let pages = (regs.rsi + 4095) / 4096;
	if (pages == 0) {
		pages = 1;
	};
	const base = sched::user_alloc(pages);
	if (base == 0) {
		return errno(-12);
	};
	for (let i = 0z; i < (pages * 4096): size; i += 1) {
		*((base + (i: uintptr)): *u8) = 0;
	};
	return base: u64;
};

fn tb_uname(regs: *architecture::registers) u64 = {
	const p = regs.rdi: uintptr;
	zero_bytes(p, 390);
	put_field(p, 0, *(&"Linux": *[]u8));
	put_field(p, 65, sys::config_hostname());
	put_field(p, 130, *(&"6.0": *[]u8));
	put_field(p, 195, *(&"Bunix/TuxBun": *[]u8));
	put_field(p, 260, *(&"x86_64": *[]u8));
	return 0;
};

fn tb_arch_prctl(regs: *architecture::registers) u64 = {
	switch (regs.rdi) {
	case 0x1002 => // ARCH_SET_FS
		sched::set_fsbase(regs.rsi);
		return 0;
	case 0x1001 => // ARCH_SET_GS
		sched::set_gsbase(regs.rsi);
		return 0;
	case 0x1003 => // ARCH_GET_FS
		put_u64(regs.rsi: uintptr, sched::fsbase_of());
		return 0;
	case 0x1004 => // ARCH_GET_GS
		put_u64(regs.rsi: uintptr, sched::gsbase_of());
		return 0;
	case =>
		return errno(-22);
	};
};

fn tb_ioctl(regs: *architecture::registers) u64 = {
	if (regs.rdi > 2) {
		return errno(-9);
	};
	if (regs.rsi == 0x5413) { // TIOCGWINSZ
		put_u16(regs.rdx: uintptr, console::screen_rows(): u16);
		put_u16((regs.rdx + 2): uintptr, console::screen_cols(): u16);
		put_u16((regs.rdx + 4): uintptr, 0);
		put_u16((regs.rdx + 6): uintptr, 0);
		return 0;
	};
	if (regs.rsi == 0x5401) { // TCGETS: a zeroed termios is enough
		zero_bytes(regs.rdx: uintptr, 36);
		return 0;
	};
	return errno(-25);
};

fn tb_clock(regs: *architecture::registers) u64 = {
	// CLOCK_REALTIME and CLOCK_MONOTONIC both read the boot clock here.
	const ms = net::now_ms();
	put_u64(regs.rsi: uintptr, ms / 1000);
	put_u64((regs.rsi + 8): uintptr, (ms % 1000) * 1000000);
	return 0;
};

fn tb_gettimeofday(regs: *architecture::registers) u64 = {
	const ms = net::now_ms();
	put_u64(regs.rdi: uintptr, ms / 1000);
	put_u64((regs.rdi + 8): uintptr, (ms % 1000) * 1000);
	if (regs.rsi != 0) {
		zero_bytes(regs.rsi: uintptr, 8);
	};
	return 0;
};

fn tb_getrandom(regs: *architecture::registers) u64 = {
	let x = net::now_ms() ^ 0x9E3779B97F4A7C15u64
		^ ((sched::current_id(): u64) << 32);
	for (let i = 0u64; i < regs.rsi; i += 1) {
		let b = ((x >> ((i % 8) * 8)): u8) ^ ((i * 37 + 3): u8);
		if (i % 8 == 7) {
			x ^= x << 13;
			x ^= x >> 7;
			x ^= x << 17;
		};
		*((regs.rdi: uintptr + (i: uintptr)): *u8) = b;
	};
	return regs.rsi;
};

fn tb_getcwd(regs: *architecture::registers) u64 = {
	const cwds = fs::cwd();
	const cwd = *(&cwds: *[]u8);
	if ((len(cwd): u64) + 1 > regs.rsi) {
		return errno(-34);
	};
	for (let i = 0z; i < len(cwd); i += 1) {
		*((regs.rdi: uintptr + (i: uintptr)): *u8) = cwd[i];
	};
	*((regs.rdi: uintptr + (len(cwd): uintptr)): *u8) = 0;
	return (len(cwd): u64) + 1;
};

fn tb_chdir(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	return if (fs::chdir(*(&p: *str))) 0 else errno(-2);
};

fn tb_access(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	return if (fs::stat(*(&p: *str), &st)) 0 else errno(-2);
};

// Bunix node mode keeps permission bits in the low 12 bits and the owner
// in the top nibble; Linux wants S_IFDIR/S_IFREG ORed over the perms.
fn linux_mode(st: *fs::filestat) u32 = {
	const t: u32 = if (st.isdir) 16384 else 32768;
	return t | (st.mode & 4095);
};

fn tb_fill_stat(p: uintptr, st: *fs::filestat, ino: u64, mode: u32) void = {
	zero_bytes(p, 144);
	put_u64(p, 1);
	put_u64(p + 8, ino);
	put_u64(p + 16, if (st.isdir) 2 else 1);
	put_u32off(p, 24, mode);
	put_u32off(p, 28, (st.mode >> 12) & 15);
	put_u32off(p, 32, 0);
	const sz: u64 = if (st.isdir) 4096 else st.length;
	put_u64(p + 48, sz);
	put_u64(p + 56, 4096);
	put_u64(p + 64, (sz + 511) / 512);
	put_u64(p + 72, st.mtime);
	put_u64(p + 88, st.mtime);
	put_u64(p + 104, st.mtime);
};

fn tb_stat_path(pathptr: uintptr, buf: uintptr) u64 = {
	const p = cstr(pathptr);
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&p: *str), &st)) {
		return errno(-2);
	};
	const ino = (fs::id_of(*(&p: *str)): u64) + 1;
	tb_fill_stat(buf, &st, ino, linux_mode(&st));
	return 0;
};

fn tb_fstat(regs: *architecture::registers) u64 = {
	if (regs.rdi > 2) {
		return errno(-9);
	};
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 438 };
	const m: u32 = 8192 | 438;
	tb_fill_stat(regs.rsi: uintptr, &st, regs.rdi + 1, m);
	return 0;
};

fn tb_newfstatat(regs: *architecture::registers) u64 = {
	// No fd table yet: only AT_FDCWD (-100) relative paths work.
	if ((regs.rdi: i64) != -100) {
		return errno(-9);
	};
	if (regs.rsi == 0) {
		return errno(-2);
	};
	return tb_stat_path(regs.rsi: uintptr, regs.rdx: uintptr);
};

fn tb_statx(regs: *architecture::registers) u64 = {
	if ((regs.rdi: i64) != -100) {
		return errno(-9);
	};
	if (regs.rsi == 0) {
		return errno(-2);
	};
	const p = cstr(regs.rsi: uintptr);
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&p: *str), &st)) {
		return errno(-2);
	};
	const buf = regs.r10: uintptr;
	zero_bytes(buf, 256);
	put_u32off(buf, 0, 2047);
	put_u32off(buf, 4, 4096);
	put_u32off(buf, 16, if (st.isdir) 2 else 1);
	put_u32off(buf, 20, (st.mode >> 12) & 15);
	put_u16(buf + 28, linux_mode(&st): u16);
	put_u64(buf + 32, (fs::id_of(*(&p: *str)): u64) + 1);
	const sz: u64 = if (st.isdir) 4096 else st.length;
	put_u64(buf + 40, sz);
	put_u64(buf + 48, (sz + 511) / 512);
	put_u64(buf + 64, st.mtime);
	put_u64(buf + 96, st.mtime);
	put_u64(buf + 112, st.mtime);
	return 0;
};

export fn tuxbun_handle(regs: *architecture::registers) uintptr = {
	switch (regs.rax) {
	case 0 =>
		regs.rax = tb_read(regs);
		return regs: uintptr;
	case 1 =>
		regs.rax = tb_write(regs);
		return regs: uintptr;
	case 3 =>
		regs.rax = if (regs.rdi <= 2) 0 else errno(-9);
		return regs: uintptr;
	case 9 =>
		regs.rax = tb_mmap(regs);
		return regs: uintptr;
	case 10, 11 =>
		// mprotect/munmap: pages are always writable here; leak them.
		regs.rax = 0;
		return regs: uintptr;
	case 12 =>
		regs.rax = sched::tux_brk(regs.rdi: uintptr): u64;
		return regs: uintptr;
	case 13 =>
		// rt_sigaction: pretend installed; delivery is not wired up.
		regs.rax = 0;
		return regs: uintptr;
	case 14 =>
		if (regs.rsi != 0) {
			zero_bytes(regs.rsi: uintptr, 8);
		};
		regs.rax = 0;
		return regs: uintptr;
	case 16 =>
		regs.rax = tb_ioctl(regs);
		return regs: uintptr;
	case 20 =>
		regs.rax = tb_writev(regs);
		return regs: uintptr;
	case 21 =>
		regs.rax = tb_access(regs);
		return regs: uintptr;
	case 4, 6 => // stat, lstat (links are followed either way)
		regs.rax = tb_stat_path(regs.rdi: uintptr, regs.rsi: uintptr);
		return regs: uintptr;
	case 5 => // fstat
		regs.rax = tb_fstat(regs);
		return regs: uintptr;
	case 262 => // newfstatat
		regs.rax = tb_newfstatat(regs);
		return regs: uintptr;
	case 263 => // statx
		regs.rax = tb_statx(regs);
		return regs: uintptr;
	case 24 =>
		regs.rax = 0;
		return sched::tick(regs);
	case 35 => { // nanosleep
		const req = regs.rdi: uintptr;
		const ms = *((req): *u64) * 1000
			+ (*((req + 8: uintptr): *u64) / 1000000);
		regs.rax = 0;
		sched::sleep_start(ms);
		return sched::tick(regs);
	};
	case 39, 186 => // getpid, gettid
		regs.rax = sched::current_id(): u64;
		return regs: uintptr;
	case 60, 231 => // exit, exit_group
		sched::retire_with(regs.rdi & 0xFF);
		return sched::tick(regs);
	case 63 =>
		regs.rax = tb_uname(regs);
		return regs: uintptr;
	case 72 =>
		regs.rax = if (regs.rdi <= 2) 0 else errno(-9);
		return regs: uintptr;
	case 79 =>
		regs.rax = tb_getcwd(regs);
		return regs: uintptr;
	case 80 =>
		regs.rax = tb_chdir(regs);
		return regs: uintptr;
	case 96, 97, 98, 99, 302 =>
		// getrlimit/setrlimit/getrusage/sysinfo/prlimit64: unlimited.
		const old = if (regs.rax == 302) regs.r10 else regs.rsi;
		if (old != 0) {
			zero_bytes(old: uintptr, 16);
		};
		regs.rax = 0;
		return regs: uintptr;
	case 102, 104, 106, 108, 110 =>
		// getuid getgid geteuid getegid getppid: root, no parent shown.
		regs.rax = 0;
		return regs: uintptr;
	case 111 =>
		regs.rax = sched::current_id(): u64;
		return regs: uintptr;
	case 158 =>
		regs.rax = tb_arch_prctl(regs);
		return regs: uintptr;
	case 218 => // set_tid_address
		regs.rax = sched::current_id(): u64;
		return regs: uintptr;
	case 228 =>
		regs.rax = tb_clock(regs);
		return regs: uintptr;
	case 229 =>
		put_u64(regs.rsi: uintptr, 0);
		put_u64((regs.rsi + 8): uintptr, 1000000);
		regs.rax = 0;
		return regs: uintptr;
	case 273, 334 => // set_robust_list ok; rseq unsupported
		regs.rax = if (regs.rax == 273) 0 else errno(-38);
		return regs: uintptr;
	case 318 =>
		regs.rax = tb_getrandom(regs);
		return regs: uintptr;
	case =>
		regs.rax = errno(-38);
		return regs: uintptr;
	};
};
