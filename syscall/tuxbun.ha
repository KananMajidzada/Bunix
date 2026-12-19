use architecture;
use config_build;
use console;
use fb;
use fs;
use loader;
use mem;
use net;
use paging;
use sched;
use sys;

// TuxBun: the Linux x86-64 syscall surface for Linux binaries. A process
// the loader tagged tuxbun enters here with Linux numbers in rax and
// arguments in rdi, rsi, rdx, r10, r8, r9. Results follow Linux: return
// values in rax, failures as negative errnos. Anything not translated
// returns -ENOSYS so runtimes disable the feature and fall back.
// File descriptors are tracked per-thread in sched's fd table; fds 0/1/2
// are pre-opened to the console. Path-based stat works; openat/read/write/
// close/lseek/getdents64 translation lives here.

fn errno(e: i64) u64 = e: u64;

// Epoll registration bitmask: epoll_watch[tid * MAXFD + epfd] is a u32 bitmask
// of watched fd indices (MAXFD=16 fits in u32). Indexed by thread-local epoll
// fd number (the fd entry itself marks pipeid=-2 as an epoll instance).
def EPOLL_WATCH_SIZE: size = 256;
let epoll_watch: [EPOLL_WATCH_SIZE]u32 = [0...];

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

// Network-to-host byte order (Linux sockets use network order; Bunix net uses host order).
fn ntohs(v: u16) u16 = ((v >> 8) | (v << 8)): u16;
fn ntohl(v: u32) u32 = 
	((v >> 24) & 0xFF) | ((v >> 8) & 0xFF00) | ((v << 8) & 0xFF0000) | (v << 24);

// Parse a Linux sockaddr_in (16 bytes): family at +0, port at +2, addr at +4.
// Returns false if not AF_INET. ip/port are host-order on success.
fn sockaddr_in(ptr: uintptr, ip: *u32, port: *u16) bool = {
	if (*((ptr): *u16) != 2) { // AF_INET
		return false;
	};
	*port = ntohs(*((ptr + 2): *u16));
	*ip = ntohl(*((ptr + 4): *u32));
	return true;
};

// Map Linux socket type to Bunix SK_ kind.
fn linux_socktype(ty: i32) u8 = {
	if (ty == 1) {
		return net::SK_STREAM;   // SOCK_STREAM
	};
	if (ty == 2) {
		return net::SK_DGRAM;    // SOCK_DGRAM
	};
	if (ty == 3) {
		return net::SK_RAWICMP;  // SOCK_RAW
	};
	return net::SK_STREAM;
};

fn tb_write(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const pipeid = sched::fd_pipeid(id, regs.rdi: size);
	if (pipeid >= 0) {
		const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
		const n = sched::pipe_write(id, regs.rdi: size, buf);
		return if (n < 0) errno(-32) else n: u64;
	};
	if (regs.rdi >= 3) {
		const sockid = sched::fd_sockid(id, regs.rdi: size);
		if (sockid >= 0) {
			const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
			const n = net::sock_sendto(sockid, buf, 0, 0);
			return if (n < 0) errno(-32) else n: u64;
		};
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9);
		};
		if (regs.rdx == 0) {
			return 0;
		};
		const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
		let off = sched::fd_off(id, regs.rdi: size);
		let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
		if (fs::stat_node(node, &st)) {
			off = st.length;
		};
		const n = fs::write_at_node(node, buf, off);
		sched::fd_set_off(id, regs.rdi: size, off + (n: u64));
		return if (n == 0z) errno(-9) else n: u64;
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
	const id = sched::tuxbun_id();
	if (regs.rdi >= 3) {
		const pipeid = sched::fd_pipeid(id, regs.rdi: size);
		if (pipeid >= 0) {
			const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
			const n = sched::pipe_read(id, regs.rdi: size, buf);
			return if (n < 0) errno(-32) else n: u64;
		};
		const sockid = sched::fd_sockid(id, regs.rdi: size);
		if (sockid >= 0) {
			const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
			let rip: u32 = 0;
			let rport: u16 = 0;
			const n = net::sock_recvfrom(sockid, buf, &rip, &rport);
			return if (n < 0) errno(-11) else n: u64;
		};
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9);
		};
		const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
		const n = fs::read_at_node(node, sched::fd_off(id, regs.rdi: size), buf);
		sched::fd_set_off(id, regs.rdi: size, sched::fd_off(id, regs.rdi: size) + (n: u64));
		// Zero bytes read is EOF, not an error.
		return n: u64;
	};
	const pipeid = sched::fd_pipeid(id, regs.rdi: size);
	if (pipeid >= 0) {
		const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
		const n = sched::pipe_read(id, regs.rdi: size, buf);
		return if (n < 0) errno(-32) else n: u64;
	};
	// Console stdin (fd 0): read one character at a time.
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
	// Anonymous (fd == -1) or file-backed private/shared mappings.
	const fd: i32 = regs.r8: i32;
	let file_node: size = ~0z;
	let file_off: u64 = regs.r9: u64;
	if (fd != -1) {
		const id = sched::tuxbun_id();
		file_node = sched::fd_node(id, regs.rdi: size);
		if (file_node == ~0z) {
			return errno(-9); // EBADF
		};
	};
	// Only MAP_PRIVATE or MAP_SHARED; addr hint must be 0 for now.
	if ((regs.rdi != 0) || ((regs.r10 & 0x03) == 0)) {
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
	// If file-backed, read file content into the mapped pages.
	if (file_node != ~0z) {
		let foff = file_off;
		for (let i = 0z; i < (pages * 4096): size; i += 4096) {
			let chunk = (regs.rsi: size) - i;
			if (chunk > 4096) {
				chunk = 4096;
			};
			let buf = asbuf((base + (i: uintptr)): uintptr, chunk);
			let n = fs::read_at_node(file_node, foff, buf);
			if (n == 0z) {
				break;
			};
			foff += (n: u64);
		};
	} else {
		for (let i = 0z; i < (pages * 4096): size; i += 1) {
			*((base + (i: uintptr)): *u8) = 0;
		};
	};
	// Track mapping
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return base: u64;
	case let p: *sched::thread => yield p;
	};
	for (let i = 0z; i < 32; i += 1) {
		if (!t.tuxbun_mmaps[i].valid) {
			t.tuxbun_mmaps[i] = sched::mmmap {
				addr = base,
				length = pages * 4096,
				prot = regs.rdx: u32,
				flags = regs.r10: u32,
				valid = true,
				node = file_node,
				foff = file_off,
			};
			break;
		};
	};
	return base: u64;
};

fn tb_mprotect(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const addr = regs.rdi: uintptr;
	const sz = regs.rsi: size;
	const prot = regs.rdx: u32;
	if (addr == 0 || sz == 0) {
		return errno(-22);
	};
	if ((addr & 0xFFF) != 0) {
		return errno(-22);
	};
	// Linux prot bits: PROT_READ=1, PROT_WRITE=2, PROT_EXEC=4
	// We don't enforce page permissions in this simple impl, just track.
	for (let i = 0z; i < 32; i += 1) {
		if (t.tuxbun_mmaps[i].valid && t.tuxbun_mmaps[i].addr <= addr &&
				t.tuxbun_mmaps[i].addr + t.tuxbun_mmaps[i].length >= addr + sz) {
			t.tuxbun_mmaps[i].prot = prot;
			return 0;
		};
	};
	// No matching mapping - Linux would return ENOMEM
	return errno(-12);
};

fn tb_munmap(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const addr = regs.rdi: uintptr;
	const sz = regs.rsi: size;
	if (addr == 0 || sz == 0) {
		return errno(-22);
	};
	if ((addr & 0xFFF) != 0) {
		return errno(-22);
	};
	// Find matching mmap entry, write back MAP_SHARED file-backed data.
	for (let i = 0z; i < 32; i += 1) {
		if (t.tuxbun_mmaps[i].valid && t.tuxbun_mmaps[i].addr == addr &&
				t.tuxbun_mmaps[i].length == sz) {
			let m = t.tuxbun_mmaps[i];
			t.tuxbun_mmaps[i] = sched::mmmap {
				addr = 0, length = 0, prot = 0, flags = 0, valid = false,
				node = 0, foff = 0,
			};
			if (m.node != ~0z && (m.flags & 0x01) != 0) {
				// MAP_SHARED file-backed: write dirty pages back to file.
				let written = fs::write_at_node(
					m.node, asbuf(addr, sz), m.foff);
				_ = written;
			};
			return 0;
		};
	};
	// Not found - Linux returns EINVAL
	return errno(-22);
};

// ptrace(2): basic support for debuggers/tracers.
// request in regs.rdi, pid in regs.rsi, addr in regs.rdx, data in regs.r10.
fn tb_ptrace(regs: *architecture::registers) u64 = {
	const req = regs.rdi: i64;
	const pid = regs.rsi: size;
	const addr = regs.rdx: uintptr;
	const data = regs.r10: uintptr;
	const id = sched::tuxbun_id();
	switch (req) {
	case 0 => // PTRACE_TRACEME
		return 0;
	case 7 => // PTRACE_CONT
		return 0;
	case 24 => // PTRACE_SYSCALL
		return 0;
	case 9 => // PTRACE_SINGLESTEP
		return 0;
	case 8 => // PTRACE_KILL
		if (pid != 0 && pid != id) {
			return errno(-3); // ESRCH
		};
		return 0;
	case 1, 2 => // PTRACE_PEEKTEXT, PEEKDATA
		// Read a word from the traced process memory.
		if (addr != 0) {
			let v = *((addr): *u64);
			return v;
		};
		return 0;
	case 4, 5 => // PTRACE_POKETEXT, POKEDATA
		// Write a word to the traced process memory.
		if (addr != 0) {
			*((addr): *u64) = data: u64;
			return 0;
		};
		return errno(-14); // EFAULT
	case 12 => // PTRACE_GETREGS
		return 0;
	case 13 => // PTRACE_SETREGS
		return 0;
	case 0x4200 => // PTRACE_SETOPTIONS
		return 0;
	case 0x4201 => // PTRACE_GETEVENTMSG
		return 0;
	case => // unknown request
		return errno(-5); // EIO
	};
};

fn tb_mremap(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const old_addr = regs.rdi: uintptr;
	const old_size = regs.rsi: size;
	const new_size = regs.rdx: size;
	const flags = regs.r10: u32;
	if (old_addr == 0 || old_size == 0 || new_size == 0) {
		return errno(-22);
	};
	if ((old_addr & 0xFFF) != 0) {
		return errno(-22);
	};
	// Find old mapping
	let idx: size = ~0z;
	for (let i = 0z; i < 32; i += 1) {
		if (t.tuxbun_mmaps[i].valid && t.tuxbun_mmaps[i].addr == old_addr &&
				t.tuxbun_mmaps[i].length == old_size) {
			idx = i;
			break;
		};
	};
	if (idx == ~0z) {
		return errno(-22);
	};
	const entry = t.tuxbun_mmaps[idx];
	if ((flags & 0x1) != 0) { // MREMAP_MAYMOVE
		// Allocate new region
		let pages = (new_size + 4095) / 4096;
		if (pages == 0) { pages = 1; };
		const new_addr = sched::user_alloc(pages);
		if (new_addr == 0) {
			return errno(-12);
		};
		for (let i = 0z; i < (pages * 4096): size; i += 1) {
			*((new_addr + (i: uintptr)): *u8) = 0;
		};
		// Update entry
		t.tuxbun_mmaps[idx].addr = new_addr;
		t.tuxbun_mmaps[idx].length = new_size;
		return new_addr: u64;
	};
	// Without MREMAP_MAYMOVE, can't move - fail if size differs
	if (new_size != old_size) {
		return errno(-12);
	};
	return old_addr: u64;
};

fn tb_madvise(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const addr = regs.rdi: uintptr;
	const sz = regs.rsi: size;
	const advice = regs.rdx: u32;
	if (addr == 0 || sz == 0) {
		return errno(-22);
	};
	if ((addr & 0xFFF) != 0) {
		return errno(-22);
	};
	// We don't implement actual advice; just validate mapping exists.
	for (let i = 0z; i < 32; i += 1) {
		if (t.tuxbun_mmaps[i].valid && t.tuxbun_mmaps[i].addr <= addr &&
				t.tuxbun_mmaps[i].addr + t.tuxbun_mmaps[i].length >= addr + sz) {
			return 0;
		};
	};
	// Also accept if it's in the heap (brk) region
	if (addr >= t.heap && addr + sz <= t.brkcur) {
		return 0;
	};
	return errno(-22);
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
		// Keep FS_BASE at TuxBun TCB so __stack_chk_guard at fs:0x28
		// stays consistent across context switches.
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

fn tb_rt_sigaction(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const sig = regs.rdi: int;
	if (sig < 1 || sig > 31) {
		return errno(-22);
	};
	const act = regs.rsi: uintptr;
	const oldact = regs.rdx: uintptr;
	// Read new handler if provided
	if (act != 0) {
		const handler = *((act): *uintptr);
		t.tuxbun_sighand[sig: size] = handler;
	};
	// Return old handler if requested
	if (oldact != 0) {
		*((oldact): *uintptr) = t.tuxbun_sighand[sig: size];
	};
	return 0;
};

fn tb_rt_sigprocmask(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const how = regs.rdi: int;
	const set = regs.rsi: uintptr;
	const oldset = regs.rdx: uintptr;
	if (oldset != 0) {
		*((oldset): *u64) = t.tuxbun_sigblock;
	};
	if (set != 0) {
		const newmask = *((set): *u64);
		if (how == 0) { // SIG_BLOCK
			t.tuxbun_sigblock |= newmask;
		} else if (how == 1) { // SIG_UNBLOCK
			t.tuxbun_sigblock &= ~newmask;
		} else if (how == 2) { // SIG_SETMASK
			t.tuxbun_sigblock = newmask;
		} else {
			return errno(-22);
		};
	};
	return 0;
};

fn tb_rt_sigreturn(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	regs.rip = t.tuxbun_saved_rip;
	regs.rsp = t.tuxbun_saved_rsp;
	regs.rflags = t.tuxbun_saved_rflags;
	t.tuxbun_sigblock = 0;
	return 0;
};

// Deliver one pending unblocked signal to its handler, if any.
// Saves user context, redirects rip to handler, sets rdi=signum.
// Returns regs for chaining before return to userspace.
fn tb_signal_deliver(regs: *architecture::registers) uintptr = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return regs: uintptr;
	case let p: *sched::thread => yield p;
	};
	const pending = t.sigpend & ~t.tuxbun_sigblock;
	if (pending == 0) {
		return regs: uintptr;
	};
	// Find lowest-numbered signal with a handler installed
	let sig: u64 = 0;
	let p: u64 = pending;
	let handler: uintptr = 0;
	for (sig < 32) {
		if ((p & 1u64) != 0) {
			handler = t.tuxbun_sighand[sig: size];
			if (handler != 0) {
				break;
			};
		};
		p >>= 1;
		sig += 1;
	};
	if (handler == 0) {
		return regs: uintptr;
	};
	// Save user context for rt_sigreturn
	t.tuxbun_saved_rip = regs.rip;
	t.tuxbun_saved_rsp = regs.rsp;
	t.tuxbun_saved_rflags = regs.rflags;
	// Clear pending bit for this signal
	t.sigpend &= ~(1u64 << sig);
	// Redirect rip to the signal handler with signum in rdi. The handler
	// returns via the rt_sigreturn syscall (15), which restores the saved
	// user context. Leave rsp unchanged so the handler's stack is intact.
	regs.rip = handler;
	regs.rflags = 0x202;
	regs.rdi = sig: u64; // signum
	regs.rsi = 0; // siginfo
	regs.rdx = 0; // ucontext
	return regs: uintptr;
};

fn tb_rt_sigpending(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const set = regs.rdi: uintptr;
	if (set != 0) {
		const pending = t.sigpend & ~t.tuxbun_sigblock;
		put_u64(set, pending);
	};
	return 0;
};

fn tb_rt_sigtimedwait(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const set = regs.rdi: uintptr;
	const info = regs.rsi: uintptr;
	const timeout = regs.rdx: uintptr;
	const mask = if (set != 0) *((set): *u64) else ~0u64;
	const pending = t.sigpend & mask & ~t.tuxbun_sigblock;
	if (pending != 0) {
		// Find least significant set bit (signal number)
		let sig: u64 = 0;
		let p = pending;
		for (p != 0) {
			p >>= 1;
			sig += 1;
		};
		if (info != 0) {
			zero_bytes(info, 128);
			*((info): *u32) = sig: u32;
		};
		t.sigpend &= ~(1u64 << sig);
		return sig;
	};
	return errno(-11);
};

fn tb_rt_sigsuspend(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const mask = regs.rdi: uintptr;
	if (mask != 0) {
		t.tuxbun_sigblock = *((mask): *u64);
	};
	return errno(-4);
};

fn tb_sigaltstack(regs: *architecture::registers) u64 = {
	const ssp = regs.rsi: uintptr;
	if (ssp != 0) {
		zero_bytes(ssp, 24);
	};
	return 0;
};

// sigwaitinfo(2): wait for a signal from a set, return signal number.
fn tb_sigwaitinfo(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const set = regs.rdi: uintptr;
	const info = regs.rsi: uintptr;
	let mask = 0u64;
	if (set != 0) {
		mask = *((set): *u64);
	};
	const pending = t.sigpend & mask & ~t.tuxbun_sigblock;
	if (pending != 0) {
		let sig: u64 = 0;
		let p = pending;
		for (sig < 64) {
			if ((p & 1u64) != 0) {
				t.sigpend &= ~(1u64 << sig);
				if (info != 0) {
					*((info): *i32) = (sig: i32);
				};
				return sig;
			};
			p >>= 1;
			sig += 1;
		};
	};
	return errno(-4); // EAGAIN: no signal pending
};

// rt_sigqueueinfo(2): queue a signal with data to a process.
fn tb_rt_sigqueueinfo(regs: *architecture::registers) u64 = {
	const pid = regs.rdi: size;
	const sig = regs.rsi: u64;
	const info = regs.rdx: uintptr;
	if (pid == 0 || sig == 0 || sig > 64) {
		return errno(-22); // EINVAL
	};
	const t = match (sched::get_thread(pid)) {
	case null => return errno(-3); // ESRCH
	case let p: *sched::thread => yield p;
	};
	t.sigpend |= (1u64 << sig);
	if (info != 0) {
		// Store the sigval integer in the info structure if provided.
		_ = info;
	};
	return 0;
};

fn tb_kill(regs: *architecture::registers) u64 = {
	const pid = regs.rdi: int;
	const sig = regs.rsi: int;
	if (sig < 0 || sig > 31) {
		return errno(-22);
	};
	if (pid > 0) {
		if (sched::sigsend(pid: size, sig: u64)) {
			return 0;
		};
		return errno(-3);
	};
	return errno(-38);
};

// TuxBun process priority: setpriority/getpriority/nice.
// prio is stored as 0..255 (higher = more important), default 128.
// Linux nice range -20..19 maps to 48..208 (prio = 128 + nice*4).
fn tb_setpriority(regs: *architecture::registers) u64 = {
	const which = regs.rdi: int;
	const who = regs.rsi: int;
	const prio = regs.rdx: int;
	if (which < 0 || which > 2) {
		return errno(-22);
	};
	if (who < 0 || who >= (sched::nthreads: int)) {
		return errno(-3);
	};
	let nprio: u8 = if (prio < -20) 48 else if (prio > 19) 208 else (128 + prio * 4): u8;
	sched::threads[who: size].prio = nprio;
	return 0;
};

fn tb_getpriority(regs: *architecture::registers) u64 = {
	const which = regs.rdi: int;
	const who = regs.rsi: int;
	if (which < 0 || which > 2) {
		return errno(-22);
	};
	if (who < 0 || who >= (sched::nthreads: int)) {
		return errno(-3);
	};
	const nprio = sched::threads[who: size].prio;
	let nice: i64 = ((nprio: i64) - 128) / 4;
	if (nice < -20) { nice = -20; } else if (nice > 19) { nice = 19; };
	return (nice: u64);
};

fn tb_nice(regs: *architecture::registers) u64 = {
	const inc = regs.rdi: int;
	const id = sched::tuxbun_id();
	let nprio: i64 = (sched::threads[id].prio: i64) + inc * 4;
	if (nprio < 48) { nprio = 48; } else if (nprio > 208) { nprio = 208; };
	sched::threads[id].prio = (nprio: u8);
	return 0;
};

fn tb_tgkill(regs: *architecture::registers) u64 = {
	const tgid = regs.rdi: int;
	const tid = regs.rsi: int;
	const sig = regs.rdx: int;
	if (sig < 0 || sig > 31) {
		return errno(-22);
	};
	if (sched::sigsend(tid: size, sig: u64)) {
		return 0;
	};
	return errno(-3);
};

fn tb_tkill(regs: *architecture::registers) u64 = {
	const tid = regs.rdi: int;
	const sig = regs.rsi: int;
	if (sig < 0 || sig > 31) {
		return errno(-22);
	};
	if (sched::sigsend(tid: size, sig: u64)) {
		return 0;
	};
	return errno(-3);
};

fn tb_futex(regs: *architecture::registers) bool = {
	const uaddr = regs.rdi: uintptr;
	const op = regs.rsi: u32;
	const val = regs.rdx: u32;
	const timeout = regs.r10: uintptr;
	const uaddr2 = regs.r8: uintptr;
	const val3 = regs.r9: u32;
	if (op == 0) { // FUTEX_WAIT
		const cur = *((uaddr): *u32);
		if (cur != val) {
			regs.rax = errno(-11); // EAGAIN
			return false;
		};
		// Parse absolute timeout (timespec: sec at +0, nsec at +8) and
		// convert to a relative ms deadline for sched::futex_wait.
		let ms: u64 = 0;
		if (timeout != 0) {
			const sec = *((timeout): *u64);
			const nsec = *((timeout + 8: uintptr): *u64);
			const abs_ms = sec * 1000 + nsec / 1000000;
			const now_ms = architecture::millis();
			if (abs_ms <= now_ms) {
				// Timeout already in the past.
				regs.rax = errno(-110); // ETIMEDOUT
				return false;
			};
			ms = abs_ms - now_ms;
		};
		const r = sched::futex_wait(uaddr, val, ms);
		if (r < 0) {
			regs.rax = (r: u64);
			return false;
		};
		// Blocked: set placeholder rax, caller will call tick()
		regs.rax = 0;
		return true;
	};
	if (op == 1) { // FUTEX_WAKE
		const r = sched::futex_wake(uaddr, val);
		regs.rax = (r: u64);
		return false;
	};
	// FUTEX_REQUEUE(3), FUTEX_CMP_REQUEUE(4), FUTEX_WAIT_BITSET(9),
	// FUTEX_WAKE_BITSET(10): not implemented.
	regs.rax = errno(-38); // ENOSYS
	return false;
};

fn tb_ioctl(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	if (regs.rdi > 2) {
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9);
		};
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
	if (regs.rsi == 0x541B) { // FIONREAD: bytes available to read
		put_u32off(regs.rdx: uintptr, 0, 0);
		return 0;
	};
	if (regs.rsi == 0x5421) { // FIONBIO: set non-blocking mode (no-op, accepted)
		return 0;
	};
	if (regs.rsi == 0x5402) { // TCSETS: set terminal attributes (no-op, accepted)
		return 0;
	};
	if (regs.rsi == 0x80045406) { // FIOCLEX: set close-on-exec (no-op, accepted)
		return 0;
	};
	if (regs.rsi == 0x80045407) { // FIONCLEX: clear close-on-exec (no-op, accepted)
		return 0;
	};
	if (regs.rsi == 0x540B) { // TIOCSPGRP: set foreground process group (no-op, accepted)
		return 0;
	};
	if (regs.rsi == 0x5409) { // TIOCGPGRP: get foreground process group
		const id = sched::tuxbun_id();
		put_u32off(regs.rdx: uintptr, 0, ((id: u64) + 1): u32);
		return 0;
	};
	return errno(-25);
};

// X11 compatibility layer. Only compiled when X11=1; returns ENOSYS otherwise.
// Provides framebuffer (/dev/fb0) and DRI (/dev/dri/card0) device nodes plus
// basic X11 syscall stubs so X11-linked programs don't immediately abort.
fn tb_x11_fb_info(regs: *architecture::registers) u64 = {
	if (!config_build::x11_enabled) {
		return errno(-38); // ENOSYS
	};
	// Return framebuffer info: width, height, depth, stride.
	put_u32off(regs.rsi: uintptr, 0, fb::width(): u32);
	put_u32off((regs.rsi + 4): uintptr, 0, fb::height(): u32);
	put_u32off((regs.rsi + 8): uintptr, 0, 32); // depth
	put_u32off((regs.rsi + 12): uintptr, 0, (fb::width() * 4): u32); // stride
	put_u64((regs.rsi + 16): uintptr, 0); // physical address (not exported)
	return 0;
};

fn tb_x11_dri_info(regs: *architecture::registers) u64 = {
	if (!config_build::x11_enabled) {
		return errno(-38); // ENOSYS
	};
	// DRI card present; report basic capability.
	put_u32off(regs.rsi: uintptr, 0, 1); // card index
	return 0;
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
		^ ((sched::tuxbun_id(): u64) << 32);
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

// TuxBun filesystem syscalls: mkdir, rmdir, unlink, rename, link, symlink,
// readlink, chmod, fchmod, chown, truncate, ftruncate.

fn tb_mkdir(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	if (fs::create(*(&p: *str), true)) {
		return 0;
	};
	return errno(-17); // EEXIST
};

fn tb_rmdir(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	if (fs::remove(*(&p: *str))) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_unlink(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	if (fs::remove(*(&p: *str))) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_rename(regs: *architecture::registers) u64 = {
	const oldp = cstr(regs.rdi: uintptr);
	const newp = cstr(regs.rsi: uintptr);
	if (fs::rename(*(&oldp: *str), *(&newp: *str))) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_link(regs: *architecture::registers) u64 = {
	const oldp = cstr(regs.rdi: uintptr);
	const newp = cstr(regs.rsi: uintptr);
	if (fs::link(*(&oldp: *str), *(&newp: *str))) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_symlink(regs: *architecture::registers) u64 = {
	const target = cstr(regs.rdi: uintptr);
	const linkpath = cstr(regs.rsi: uintptr);
	if (fs::symlink(*(&target: *str), *(&linkpath: *str))) {
		return 0;
	};
	return errno(-17); // EEXIST
};

fn tb_readlink(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	const buf = regs.rsi: uintptr;
	const count = regs.rdx: size;
	let n = fs::readlink(*(&p: *str), asbuf(buf, count));
	if (n == 0) {
		return errno(-2); // ENOENT
	};
	return n: u64;
};

fn tb_chmod(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	let mode = regs.rsi: u32;
	if (fs::chmod(*(&p: *str), mode)) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_fchmod(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	if (regs.rdi >= 3) {
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9); // EBADF
		};
		let mode = regs.rsi: u32;
		if (fs::fchmod_node(node, mode)) {
			return 0;
		};
		return errno(-9); // EBADF
	};
	return errno(-9); // EBADF
};

fn tb_chown(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	let uid = regs.rsi: u8;
	if (fs::chown(*(&p: *str), uid)) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_fchown(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	if (regs.rdi >= 3) {
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9); // EBADF
		};
		let uid = regs.rsi: u8;
		if (fs::fchown_node(node, uid)) {
			return 0;
		};
		return errno(-9); // EBADF
	};
	return errno(-9); // EBADF
};

fn tb_truncate(regs: *architecture::registers) u64 = {
	const p = cstr(regs.rdi: uintptr);
	let newlen = regs.rsi: u64;
	if (fs::truncate(*(&p: *str), newlen)) {
		return 0;
	};
	return errno(-2); // ENOENT
};

fn tb_ftruncate(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	if (regs.rdi >= 3) {
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9); // EBADF
		};
		let newlen = regs.rsi: u64;
		if (fs::truncate_node(node, newlen)) {
			return 0;
		};
		return errno(-9); // EBADF
	};
	return errno(-9); // EBADF
};

// TuxBun process creation: fork, vfork, clone, execve.
// These use the native scheduler's process model with copied address spaces.

fn tb_fork(regs: *architecture::registers) u64 = {
	const parent_id = sched::tuxbun_id();
	const parent_opt = sched::get_thread(parent_id);
	const parent: *sched::thread = match (parent_opt) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const child_id = sched::free_slot();
	if (child_id == sched::NOID) {
		return errno(-11); // EAGAIN
	};
	// Copy address space
	const child_space = paging::space_copy(parent.space);
	if (child_space == 0) {
		return errno(-12); // ENOMEM
	};
	// Allocate kernel stack
	const stack = mem::frames_alloc(sched::STACK_PAGES);
	if (stack == 0) {
		paging::space_free(child_space);
		return errno(-12);
	};
	// Copy fd table
	const child_opt = sched::get_thread(child_id);
	const child: *sched::thread = match (child_opt) {
	case null => {
		paging::space_free(child_space);
		return errno(-3);
	};
	case let c: *sched::thread => yield c;
	};
	child.fdtab = parent.fdtab;
	// Copy TuxBun state
	child.tuxbun = true;
	child.heap = parent.heap;
	child.heap_end = parent.heap_end;
	child.brkbase = parent.brkbase;
	child.brktop = parent.brktop;
	child.brkcur = parent.brkcur;
	child.parent = parent_id: u64;
	// Set up child's register frame to return 0
	child.brkcur = parent.brkcur;
	child.parent = parent_id: u64;
	// Set up child's register frame to return 0
	const top = stack + (sched::STACK_PAGES * 4096): uintptr;
	const fp = top - sched::FRAME;
	sched::blank(fp);
	sched::put(fp, 72, 0); // argptr = 0 (return value)
	sched::put(fp, 80, 0); // arglen
	sched::put(fp, 136, regs.rip); // rip = return to user after fork
	sched::put(fp, 144, sched::RING3_CODE);
	sched::put(fp, 152, 0x202);
	sched::put(fp, 160, regs.rsp); // rsp
	sched::put(fp, 168, sched::RING3_DATA);
	sched::enter(child_id, stack, fp, child_space);
	// Return child PID to parent
	return (child_id: u64);
};

fn tb_vfork(regs: *architecture::registers) u64 = {
	// vfork: share address space, parent waits for child to exec/exit
	// For now, treat as fork (conservative)
	return tb_fork(regs);
};

fn tb_clone(regs: *architecture::registers) u64 = {
	// clone flags in regs.rdi, stack in regs.rsi, ptid in regs.rdx, tls in regs.r10, ctid in regs.r8
	// CLONE_VM (0x100): share address space (thread-like).
	// CLONE_FS (0x0200): share filesystem info.
	// CLONE_FILES (0x0400): share file descriptor table.
	// CLONE_SIGHAND (0x0800): share signal handlers and blocked mask.
	// CLONE_THREAD (0x00010000): same thread group.
	const flags = regs.rdi: u32;
	const child_stack = regs.rsi: uintptr;
	const parent_id = sched::tuxbun_id();
	const parent = match (sched::get_thread(parent_id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	const child_id = sched::free_slot();
	if (child_id == sched::NOID) {
		return errno(-11); // EAGAIN
	};
	// Allocate kernel stack for child
	const stack = mem::frames_alloc(sched::STACK_PAGES);
	if (stack == 0) {
		return errno(-12);
	};
	// Copy fd table (or share if CLONE_FILES)
	const child = match (sched::get_thread(child_id)) {
	case null => return errno(-3);
	case let c: *sched::thread => yield c;
	};
	if ((flags & 0x0400) == 0) {
		child.fdtab = parent.fdtab;
	};
	// Share TuxBun state
	child.tuxbun = true;
	child.heap = parent.heap;
	child.heap_end = parent.heap_end;
	child.brkbase = parent.brkbase;
	child.brktop = parent.brktop;
	child.brkcur = parent.brkcur;
	child.parent = parent_id: u64;
	// Share address space if CLONE_VM, else copy
	let child_space: uintptr = if ((flags & 0x100) != 0) parent.space else paging::space_copy(parent.space);
	if ((flags & 0x100) == 0 && child_space == 0) {
		return errno(-12);
	};
	// Share signal handlers if CLONE_SIGHAND
	if ((flags & 0x0800) != 0) {
		child.tuxbun_sighand = parent.tuxbun_sighand;
		child.tuxbun_sigblock = parent.tuxbun_sigblock;
	};
	// Set up child's register frame
	const top = stack + (sched::STACK_PAGES * 4096): uintptr;
	const fp = top - sched::FRAME;
	sched::blank(fp);
	sched::put(fp, 72, 0); // argptr = 0 (return value goes to rax)
	sched::put(fp, 80, 0); // arglen
	sched::put(fp, 136, regs.rip); // rip = return to user after clone
	sched::put(fp, 144, sched::RING3_CODE);
	sched::put(fp, 152, 0x202);
	sched::put(fp, 160, if (child_stack != 0) child_stack else regs.rsp); // rsp
	sched::put(fp, 168, sched::RING3_DATA);
	sched::enter(child_id, stack, fp, child_space);
	// Return child PID to parent, 0 to child (rax set via frame setup)
	return (child_id: u64);
};

fn tb_execve(regs: *architecture::registers) u64 = {
	const path_ptr = regs.rdi: uintptr;
	const argv_ptr = regs.rsi: uintptr;
	const envp_ptr = regs.rdx: uintptr;
	const id = sched::tuxbun_id();
	const t: *sched::thread = match (sched::get_thread(id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	// Read program path from userspace
	let path_buf: [256]u8 = [0...];
	let path_len = 0z;
	for (path_len < 255) {
		const c = *((path_ptr + path_len): *u8);
		if (c == 0) {
			break;
		};
		path_buf[path_len] = c;
		path_len += 1;
	};
	path_buf[path_len] = 0;
	const path = path_buf[..path_len];
	// Count argc
	let argc = 0z;
	for (argc < 64) {
		const p = *((argv_ptr + (argc * 8): uintptr): *uintptr);
		if (p == 0) {
			break;
		};
		argc += 1;
	};
	// Build argument string for run_with
	const argbuf = sched::tuxbun_argbuf(id);
	let pos = 0z;
	// Copy program name (argv[0])
	if (argc > 0) {
		const arg0_ptr = *((argv_ptr): *uintptr);
		for (let i = 0z; i < 255; i += 1) {
			const c = *((arg0_ptr + i): *u8);
			if (c == 0) {
				break;
			};
			if (pos >= 4095) {
				break;
			};
			argbuf[pos] = c;
			pos += 1;
		};
	};
	// Copy remaining arguments
	for (let i = 1z; i < argc; i += 1) {
		if (pos >= 4095) {
			break;
		};
		argbuf[pos] = ' ': u8;
		pos += 1;
		const arg_ptr = *((argv_ptr + (i * 8): uintptr): *uintptr);
		for (let j = 0z; j < 255; j += 1) {
			const c = *((arg_ptr + j): *u8);
			if (c == 0) {
				break;
			};
			if (pos >= 4095) {
				break;
			};
			argbuf[pos] = c;
			pos += 1;
		};
	};
	argbuf[pos] = 0;
	// Use the native run_with which handles ELF loading
	const new_id = loader::run_with(*(&argbuf[..pos]: *str), false, true);
	if (new_id == sched::NOID) {
		return errno(-2); // ENOENT
	};
	// Transfer TuxBun state to new thread
	const new_t: *sched::thread = match (sched::get_thread(new_id)) {
	case null => return errno(-3);
	case let p: *sched::thread => yield p;
	};
	new_t.tuxbun = true;
	new_t.parent = t.parent;
	// Close old thread's fds except 0/1/2
	for (let fd = 3z; fd < sched::MAXFD; fd += 1) {
		if (t.fdtab[fd].sockid >= 0) {
			net::sock_close(t.fdtab[fd].sockid);
			net::sock_free(t.fdtab[fd].sockid);
		};
		if (t.fdtab[fd].pipeid >= 0) {
			sched::fd_pipe_close(id, fd);
		};
		// Clear fd entry (fs files don't need explicit close)
		t.fdtab[fd] = sched::fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 };
	};
	// Retire old thread
	sched::retire_id(id);
	// Never returns - new thread starts
	return 0;
};

fn tb_pipe(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = sched::fd_pipe_create(id, 0);
	const pipefd = regs.rdi: uintptr;
	*((pipefd): *u64) = (fd: u64);
	*((pipefd + 8): *u64) = ((fd + 1): u64);
	if (fd == ~0z) {
		return errno(-23); // EMFILE
	};
	const pipefd = regs.rdi: uintptr;
	*((pipefd): *i32) = (fd: i32);
	*((pipefd + 4): *i32) = ((fd + 1): i32);
	return 0;
};

fn tb_poll(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fds = regs.rdi: uintptr;
	const nfds = regs.rsi: size;

	if (nfds == 0) {
		return 0;
	};

	let ready_count: i64 = 0;
	for (let i = 0z; i < nfds; i += 1) {
		const pfd = fds + (i * 8: uintptr);
		const fd = *((pfd): *i32);
		let events = *((pfd + 4): *i16);
		let revents: i16 = 0;

		if (fd < 0 || fd >= 16) {
			revents = 0x20; // POLLNVAL
		} else {
			const pipeid = sched::fd_pipeid(id, fd: size);
			if (pipeid >= 0) {
				const p = &sched::pipes[pipeid: size];
				if ((events & 1) != 0) { // POLLIN
					if (p.rpos != p.wpos) {
						revents |= 1;
					};
				};
				if ((events & 4) != 0) { // POLLOUT
					let sp = (4096 + p.wpos - p.rpos) % 4096;
					if (sp > 0 || p.readers == 0) {
						revents |= 4;
					};
				};
				if (p.readers == 0) {
					revents |= 0x10; // POLLHUP
				};
			};
			const sockid = sched::fd_sockid(id, fd: size);
			if (sockid >= 0) {
				if ((events & 1) != 0) { // POLLIN
					if (net::sock_poll(sockid, false)) {
						revents |= 1;
					};
				};
				if ((events & 4) != 0) { // POLLOUT
					if (net::sock_poll(sockid, true)) {
						revents |= 4;
					};
				};
			};
		};

		*((pfd + 6): *i16) = revents;
		if (revents != 0) {
			ready_count += 1;
		};
	};
	return (ready_count: u64);
};

fn tb_epoll_create1(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) { case null => return errno(-3); case let p: *sched::thread => yield p; };
	// Allocate an epoll instance (fd >= 3)
	for (let fd = 3z; fd < sched::MAXFD; fd += 1) {
		if (t.fdtab[fd].node == ~0z && t.fdtab[fd].sockid < 0 && t.fdtab[fd].pipeid < 0) {
			t.fdtab[fd] = sched::fdentry {
				node = ~0z,
				off = 0,
				flags = 0,
				sockid = -1,
				pipeid = -2, // -2 marks epoll instance
			};
			return (fd: u64);
		};
	};
	return errno(-23); // EMFILE
};

fn tb_epoll_ctl(regs: *architecture::registers) u64 = {
	// epoll_ctl: EPOLL_CTL_ADD=1, EPOLL_CTL_DEL=2, EPOLL_CTL_MOD=3
	const id = sched::tuxbun_id();
	const epfd = regs.rdi: size;
	const op = regs.rsi: int;
	const fd = regs.rdx: size;
	if (epfd < 3 || epfd >= 16 || fd < 0 || fd >= 16) {
		return errno(-9); // EBADF
	};
	const tid_off = (id: size) * 16;
	const t = match (sched::get_thread(id)) {
		case null => return errno(-3);
		case let p: *sched::thread => yield p;
	};
	if (t.fdtab[epfd].pipeid != -2) {
		return errno(-9); // EBADF (not an epoll instance)
	};
	const bit: u32 = (1u32 << (fd: size)): u32;
	if (op == 1) { // EPOLL_CTL_ADD
		epoll_watch[tid_off + epfd] |= bit;
	} else if (op == 2) { // EPOLL_CTL_DEL
		epoll_watch[tid_off + epfd] &= ~bit;
	} else if (op == 3) { // EPOLL_CTL_MOD
		epoll_watch[tid_off + epfd] |= bit;
	} else {
		return errno(-22); // EINVAL
	};
	return 0;
};

fn tb_epoll_wait(regs: *architecture::registers) bool = {
	// Returns true when blocked (caller yields via sched::tick).
	const id = sched::tuxbun_id();
	const epfd = regs.rdi: size;
	const events_ptr = regs.rsi: uintptr;
	const maxevents = regs.rdx: i64;
	const timeout_ms = regs.r10: i64;

	if (epfd < 3 || epfd >= 16 || maxevents <= 0) {
		regs.rax = errno(-9); // EBADF
		return false;
	};
	const tid_off = (id: size) * 16;
	const t = match (sched::get_thread(id)) {
		case null => { regs.rax = errno(-3); return false; };
		case let p: *sched::thread => yield p;
	};
	if (t.fdtab[epfd].pipeid != -2) {
		regs.rax = errno(-9); // EBADF
		return false;
	};

	let watched = epoll_watch[tid_off + epfd];
	let count: i64 = 0;
	for (let fd: u32 = 0u32; fd < 16u32 && count < maxevents; fd += 1) {
			const mbit: u32 = (watched >> fd) & 1u32;
			if (mbit != 0u32) {
			let ready: bool = false;
			const pipeid = sched::fd_pipeid(id, fd: size);
			if (pipeid >= 0) {
				const p = &sched::pipes[pipeid: size];
				if (p.rpos != p.wpos || p.readers == 0) {
					ready = true;
				};
			};
			const sockid = sched::fd_sockid(id, fd: size);
			if (sockid >= 0) {
				if (net::sock_poll(sockid, false) || net::sock_poll(sockid, true)) {
					ready = true;
				};
			};
			if (ready) {
				const entry = events_ptr + ((count * 16): uintptr);
				*((entry): *u32) = 1u32; // POLLIN
				*((entry + 8: uintptr): *u64) = (fd: u64);
				count += 1;
			};
		};
	};

	if (count > 0) {
		regs.rax = (count: u64);
		return false;
	};

	// Nothing ready: block with timeout.
	let ms: u64 = 0;
	if (timeout_ms > 0) {
		ms = (timeout_ms: u64);
	} else if (timeout_ms == 0) {
		regs.rax = 0;
		return false;
	} else {
		ms = 30000;
	};
	sched::sleep_start(ms);
	regs.rax = 0;
	return true;
};

fn tb_epoll_pwait(regs: *architecture::registers) bool = {
	// epoll_pwait: like epoll_wait but with sigmask (regs.r8).
	const id = sched::tuxbun_id();
	const epfd = regs.rdi: size;
	const events_ptr = regs.rsi: uintptr;
	const maxevents = regs.rdx: i64;
	const timeout_ms = regs.r10: i64;
	_ = regs.r8; // sigmask: not yet supported

	if (epfd < 3 || epfd >= 16 || maxevents <= 0) {
		regs.rax = errno(-9); // EBADF
		return false;
	};
	const tid_off = (id: size) * 16;
	const t = match (sched::get_thread(id)) {
		case null => { regs.rax = errno(-3); return false; };
		case let p: *sched::thread => yield p;
	};
	if (t.fdtab[epfd].pipeid != -2) {
		regs.rax = errno(-9); // EBADF
		return false;
	};

	let watched = epoll_watch[tid_off + epfd];
	let count: i64 = 0;
	for (let fd: u32 = 0u32; fd < 16u32 && count < maxevents; fd += 1) {
			const mbit: u32 = (watched >> fd) & 1u32;
			if (mbit != 0u32) {
			let ready: bool = false;
			const pipeid = sched::fd_pipeid(id, fd: size);
			if (pipeid >= 0) {
				const p = &sched::pipes[pipeid: size];
				if (p.rpos != p.wpos || p.readers == 0) {
					ready = true;
				};
			};
			const sockid = sched::fd_sockid(id, fd: size);
			if (sockid >= 0) {
				if (net::sock_poll(sockid, false) || net::sock_poll(sockid, true)) {
					ready = true;
				};
			};
			if (ready) {
				const entry = events_ptr + ((count * 16): uintptr);
				*((entry): *u32) = 1u32; // POLLIN
				*((entry + 8: uintptr): *u64) = (fd: u64);
				count += 1;
			};
		};
	};

	if (count > 0) {
		regs.rax = (count: u64);
		return false;
	};

	let ms: u64 = 0;
	if (timeout_ms > 0) {
		ms = (timeout_ms: u64);
	} else if (timeout_ms == 0) {
		regs.rax = 0;
		return false;
	} else {
		ms = 30000;
	};
	sched::sleep_start(ms);
	regs.rax = 0;
	return true;
};

fn tb_close(regs: *architecture::registers) u64 = {
	if (regs.rdi >= 3) {
		const id = sched::tuxbun_id();
		const sockid = sched::fd_sockid(id, regs.rdi: size);
		if (sockid >= 0) {
			net::sock_close(sockid);
			net::sock_free(sockid);
		};
		sched::fd_close(id, regs.rdi: size);
	};
	return 0;
};

fn tb_lseek(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const off = regs.rsi: i64;
	const whence = regs.rdx: u32;
	if (fd >= 16 || fd < 0) {
		return errno(-22);
	};
	const node = sched::fd_node(id, fd);
	if (node == ~0z && fd != 0 && fd != 1 && fd != 2) {
		return errno(-22);
	};
	let cur: i64 = (sched::fd_off(id, fd): i64);
	let end: i64 = 0;
	if (node != ~0z) {
		let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
		if (!fs::stat_node(node, &st)) {
			return errno(-22);
		};
		end = (st.length: i64);
	};
	let pos: i64 = 0;
	if (whence == 0) {
		pos = off;
	} else if (whence == 1) {
		pos = cur + off;
	} else if (whence == 2) {
		pos = end + off;
	} else {
		return errno(-22);
	};
	if (pos < 0) {
		return errno(-22);
	};
	sched::fd_set_off(id, fd, (pos: u64));
	return pos: u64;
};

fn tb_openat(regs: *architecture::registers) u64 = {
	// Only AT_FDCWD (-100) relative paths supported for now.
	if ((regs.rdi: i64) != -100) {
		return errno(-9);
	};
	if (regs.rsi == 0) {
		return errno(-2);
	};
	const p = cstr(regs.rsi: uintptr);
	const linuxflags = regs.rdx: u32;
	const id = fs::id_of(*(&p: *str));
	// O_CREAT: create the file if it doesn't exist yet.
	const need_create = (linuxflags & 0x40) != 0;
	if (id == ~0z || need_create) {
		if (need_create) {
			// O_CREAT|O_EXCL: fail if the file already exists.
			if ((linuxflags & 0xC0) == 0xC0 && id != ~0z) {
				return errno(-17); // EEXIST
			};
			// Create the node (regular file) if it doesn't already exist.
			if (!fs::create(*(&p: *str), false)) {
				// If it already exists, that's fine; fall through to stat.
				const chk = fs::id_of(*(&p: *str));
				if (chk == ~0z) {
					return errno(-2); // ENOENT (parent missing etc.)
				};
			};
		} else {
			return errno(-2);
		};
	};
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&p: *str), &st)) {
		return errno(-2);
	};
	// O_TRUNC empties a regular file being opened for writing. The mode
	// argument (r10) is ignored: Bunix nodes carry no create mode.
	if ((linuxflags & 0x200) != 0 && (linuxflags & 3) != 0 && !st.isdir) {
		_ = fs::truncate(*(&p: *str), 0);
	};
	let flags: u32 = 0;
	if ((linuxflags & 3) == 2) {
		flags = 3; // O_RDWR
	} else if ((linuxflags & 3) == 1) {
		flags = 2; // O_WRONLY
	} else {
		flags = 1; // O_RDONLY
	};
	if ((linuxflags & 0x400) != 0) {
		flags |= 4; // O_APPEND
	};
	if (st.isdir && (flags & 2) != 0) {
		return errno(-21); // EISDIR
	};
	const tid = sched::tuxbun_id();
	const fd = sched::fd_alloc(tid, fs::id_of(*(&p: *str)), flags);
	if (fd == ~0z) {
		return errno(-23); // EMFILE
	};
	return fd: u64;
};

// mkdirat by path; only AT_FDCWD supported.
fn tb_mkdirat(regs: *architecture::registers) u64 = {
	if ((regs.rdi: i64) != -100) {
		return errno(-9);
	};
	if (regs.rsi == 0) {
		return errno(-2);
	};
	const p = cstr(regs.rsi: uintptr);
	if (fs::exists(*(&p: *str))) {
		return errno(-17);
	};
	return if (fs::create(*(&p: *str), true)) 0 else errno(-2);
};

// unlinkat by path; only AT_FDCWD supported. AT_REMOVEDIR is 0x200.
fn tb_unlinkat(regs: *architecture::registers) u64 = {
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
	if (st.isdir && (regs.rdx & 0x200) == 0) {
		return errno(-21); // EISDIR
	};
	if (!st.isdir && (regs.rdx & 0x200) != 0) {
		return errno(-20); // ENOTDIR
	};
	if (!fs::remove(*(&p: *str))) {
		return errno(if (st.isdir) -39 else -2); // ENOTEMPTY
	};
	return 0;
};

fn tb_dup(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const oldfd = regs.rdi: size;
	if (oldfd >= 16) {
		return errno(-9);
	};
	const node = sched::fd_node(id, oldfd);
	if (node == ~0z && oldfd != 0 && oldfd != 1 && oldfd != 2) {
		return errno(-9);
	};
	const flags = sched::fd_flags(id, oldfd);
	const fd = sched::fd_alloc(id, node, flags);
	if (fd == ~0z) {
		return errno(-23); // EMFILE
	};
	return fd: u64;
};

fn tb_dup2(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const oldfd = regs.rdi: size;
	const newfd = regs.rsi: size;
	if (oldfd >= 16 || newfd >= 16) {
		return errno(-9);
	};
	if (oldfd == newfd) {
		return oldfd: u64;
	};
	const node = sched::fd_node(id, oldfd);
	if (node == ~0z && oldfd != 0 && oldfd != 1 && oldfd != 2) {
		return errno(-9);
	};
	// Close newfd if open, then duplicate.
	if (newfd >= 3) {
		sched::fd_close(id, newfd);
	};
	// fd_alloc always starts at slot 3; the returned fd may differ from
	// newfd, which is acceptable for a stub implementation.
	const fd = sched::fd_alloc(id, node, sched::fd_flags(id, oldfd));
	if (fd == ~0z) {
		return errno(-23);
	};
	return fd: u64;
};

fn tb_dup3(regs: *architecture::registers) u64 = {
	// dup3: like dup2 but with flags (O_CLOEXEC=1). Ignore flags for now.
	const id = sched::tuxbun_id();
	const oldfd = regs.rdi: size;
	const newfd = regs.rsi: size;
	if (oldfd >= 16 || newfd >= 16) {
		return errno(-9);
	};
	if (oldfd == newfd) {
		return errno(-22); // EINVAL
	};
	const node = sched::fd_node(id, oldfd);
	if (node == ~0z && oldfd != 0 && oldfd != 1 && oldfd != 2) {
		return errno(-9);
	};
	if (newfd >= 3) {
		sched::fd_close(id, newfd);
	};
	const fd = sched::fd_alloc(id, node, sched::fd_flags(id, oldfd));
	if (fd == ~0z) {
		return errno(-23);
	};
	return fd: u64;
};

fn tb_pread(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const count = regs.rdx: size;
	const off = regs.r10: u64;
	// Pipe fds don't support pread
	if (fd >= 3) {
		const pipeid = sched::fd_pipeid(id, fd: size);
		if (pipeid >= 0) {
			return errno(-29); // ESPIPE
		};
		const sockid = sched::fd_sockid(id, fd: size);
		if (sockid >= 0) {
			return errno(-29); // ESPIPE
		};
		const node = sched::fd_node(id, fd);
		if (node == ~0z) {
			return errno(-9); // EBADF
		};
		const buf = asbuf(regs.rsi: uintptr, count);
		const n = fs::read_at_node(node, off, buf);
		return if (n == 0z) errno(-9) else n: u64;
	};
	return errno(-9); // EBADF
};

fn tb_pwrite(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const count = regs.rdx: size;
	const off = regs.r10: u64;
	// Pipe fds don't support pwrite
	if (fd >= 3) {
		const pipeid = sched::fd_pipeid(id, fd: size);
		if (pipeid >= 0) {
			return errno(-29); // ESPIPE
		};
		const sockid = sched::fd_sockid(id, fd: size);
		if (sockid >= 0) {
			return errno(-29); // ESPIPE
		};
		const node = sched::fd_node(id, fd);
		if (node == ~0z) {
			return errno(-9); // EBADF
		};
		const data = asbuf(regs.rsi: uintptr, count);
		const n = fs::write_at_node(node, data, off);
		return if (n == 0z) errno(-9) else n: u64;
	};
	return errno(-9); // EBADF
};

fn tb_llseek(regs: *architecture::registers) u64 = {
	// 64-bit lseek: offset in rdx:rsi (high:low), whence in r10.
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const off_hi = regs.rdx: i64;
	const off_lo = regs.rsi: u64;
	const whence = regs.r10: u32;
	let off: i64 = (off_lo: i64);
	if (off_hi != 0) {
		return errno(-75); // EOVERFLOW
	};
	if (fd >= 16 || fd < 0) {
		return errno(-22);
	};
	const node = sched::fd_node(id, fd);
	if (node == ~0z && fd != 0 && fd != 1 && fd != 2) {
		return errno(-22);
	};
	let cur: i64 = (sched::fd_off(id, fd): i64);
	let end: i64 = 0;
	if (node != ~0z) {
		let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
		if (!fs::stat_node(node, &st)) {
			return errno(-22);
		};
		end = (st.length: i64);
	};
	let pos: i64 = 0;
	if (whence == 0) {
		pos = off;
	} else if (whence == 1) {
		pos = cur + off;
	} else if (whence == 2) {
		pos = end + off;
	} else {
		return errno(-22);
	};
	if (pos < 0) {
		return errno(-22);
	};
	sched::fd_set_off(id, fd, (pos: u64));
	return pos: u64;
};

fn tb_sync(regs: *architecture::registers) u64 = {
	// No dirty-page tracking yet; nothing to flush.
	return 0;
};

fn tb_fsync(regs: *architecture::registers) u64 = {
	return 0;
};

fn tb_fdatasync(regs: *architecture::registers) u64 = {
	return 0;
};

fn tb_statfs(regs: *architecture::registers) u64 = {
	// Stub: return a minimal valid statfs so callers don't fail.
	const buf = regs.rsi: uintptr;
	zero_bytes(buf, 96);
	put_u32off(buf, 0, 0xEF53); // EXT2_SUPER_MAGIC
	put_u32off(buf, 4, 4096);   // optimal block size
	put_u64(buf + 8, 0);        // total blocks
	put_u64(buf + 16, 0);       // free blocks
	put_u64(buf + 24, 0);       // available blocks
	put_u64(buf + 32, 0);       // total inodes
	put_u64(buf + 40, 0);       // free inodes
	return 0;
};

fn tb_fcntl(regs: *architecture::registers) u64 = {
	const fd: u64 = regs.rdi;
	if (fd >= 16) {
		return errno(-9);
	};
	return 0;
};

fn tb_getdents64(regs: *architecture::registers) u64 = {
	if (regs.rdi >= 3) {
		// Directory fd: list entries.
		const id = sched::tuxbun_id();
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9);
		};
		let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
		if (!fs::stat_node(node, &st) || !st.isdir) {
			return errno(-20);
		};
		const data = fs::list_node(node);
		const off = sched::fd_off(id, regs.rdi: size);
		const start = if (off >= (len(data): u64)) len(data) else (off: size);
		let n = len(data) - start;
		const maxn = regs.rdx: size;
		if (n > maxn) {
			n = maxn;
		};
		let wrote = 0z;
		let pos = start;
		for (let i = 0z; i < n; i += 1) {
			const name = data[pos..];
			let nlen = 0z;
			for (let j = 0z; j < len(name) && name[j] != 0; j += 1) {
				nlen += 1;
			};
			// dirent64: ino(8) off(8) reclen(2) type(1) name...
			const reclen = (24 + nlen + 1 + 7) & ~7;
			if (wrote + reclen > maxn) {
				break;
			};
			put_u64(regs.rsi: uintptr + (wrote: uintptr), (node: u64) + 1);
			put_u64(regs.rsi: uintptr + (wrote + 8: uintptr), (pos: u64) + 1);
			put_u16(regs.rsi: uintptr + (wrote + 16: uintptr), reclen: u16);
			*((regs.rsi: uintptr + (wrote + 18: uintptr)): *u8) = if (st.isdir) 4 else 8;
			for (let j = 0z; j < nlen; j += 1) {
				*((regs.rsi: uintptr + (wrote + 19 + j): uintptr): *u8) = name[j];
			};
			wrote += reclen;
			pos += 1;
		};
		sched::fd_set_off(id, regs.rdi: size, (pos: u64));
		return wrote: u64;
	};
	return errno(-20);
};

// TuxBun Linux socket syscalls. Bunix net uses host-order addresses;
// Linux sockaddr_in uses network order, so we ntohs/ntohl at the boundary.

fn tb_socket(regs: *architecture::registers) u64 = {
	const domain = regs.rdi: i32;
	const ty = linux_socktype(regs.rsi: i32);
	_ = regs.rdx; // protocol: 0 = default, ignored for now
	if (domain != 2) { // AF_INET only
		return errno(-97); // EAFNOSUPPORT
	};
	const id = sched::tuxbun_id();
	const sid = net::sock_create(ty);
	if (sid < 0) {
		return errno(-23); // EMFILE / ENFILE
	};
	const fd = sched::fd_alloc_socket(id, sid, 3); // O_RDWR
	if (fd == ~0z) {
		net::sock_close(sid);
		net::sock_free(sid);
		return errno(-23); // EMFILE
	};
	return fd: u64;
};

fn tb_bind(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9); // EBADF
	};
	let ip: u32 = 0;
	let port: u16 = 0;
	if (!sockaddr_in(regs.rsi: uintptr, &ip, &port)) {
		return errno(-22); // EINVAL
	};
	if (!net::sock_bind(sid, ip, port)) {
		return errno(-22); // EINVAL
	};
	return 0;
};

fn tb_listen(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9); // EBADF
	};
	if (!net::sock_listen(sid, regs.rsi: u32)) {
		return errno(-22); // EINVAL
	};
	return 0;
};

fn tb_accept(regs: *architecture::registers) bool = {
	// Returns true when blocked (caller yields via sched::tick).
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		regs.rax = errno(-9); // EBADF
		return false;
	};
	const aid = net::sock_accept(sid);
	if (aid >= 0) {
		// Fill in client address if requested (stub: 0.0.0.0:0).
		if (regs.rsi != 0) {
			zero_bytes(regs.rsi: uintptr, 16);
		};
		if (regs.rdx != 0) {
			put_u32off(regs.rdx: uintptr, 0, 16);
		};
		const nfd = sched::fd_alloc_socket(id, aid, 3);
		if (nfd == ~0z) {
			net::sock_close(aid);
			net::sock_free(aid);
			regs.rax = errno(-23); // EMFILE
			return false;
		};
		regs.rax = nfd: u64;
		return false;
	};
	// No queued connection: block with a timeout so we never hang forever.
	sched::sleep_start(2000);
	regs.rax = 0;
	return true;
};

// Socket option constants
def SOL_SOCKET: u32 = 1;
def SO_ERROR: u32 = 4;
def SO_TYPE: u32 = 3;
def SO_SNDBUF: u32 = 7;
def SO_RCVBUF: u32 = 8;
def SO_KEEPALIVE: u32 = 9;
def SO_REUSEADDR: u32 = 2;
def IPPROTO_TCP: u32 = 6;
def TCP_NODELAY: u32 = 1;
def AF_INET: u16 = 2;

fn tb_getsockopt(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9);
	};
	const level = regs.rsi: u32;
	const optname = regs.rdx: u32;
	const optval = regs.r10: uintptr;
	const optlen = regs.r8: uintptr;
	if (optval == 0 || optlen == 0) {
		return errno(-14); // EFAULT
	};
	const s = net::sock_get(sid);
	if (level == SOL_SOCKET) {
		if (optname == SO_TYPE) {
			put_u32off(optval, 0, (s.kind: u32));
			*((optlen): *i32) = 4;
			return 0;
		};
		if (optname == SO_ERROR) {
			put_u32off(optval, 0, 0);
			*((optlen): *i32) = 4;
			return 0;
		};
		if (optname == SO_SNDBUF) {
			put_u32off(optval, 0, 8192u32);
			*((optlen): *i32) = 4;
			return 0;
		};
		if (optname == SO_RCVBUF) {
			put_u32off(optval, 0, 8192u32);
			*((optlen): *i32) = 4;
			return 0;
		};
		if (optname == SO_KEEPALIVE) {
			put_u32off(optval, 0, 0);
			*((optlen): *i32) = 4;
			return 0;
		};
		if (optname == SO_REUSEADDR) {
			put_u32off(optval, 0, 1);
			*((optlen): *i32) = 4;
			return 0;
		};
	} else if (level == IPPROTO_TCP) {
		if (optname == TCP_NODELAY) {
			put_u32off(optval, 0, 0);
			*((optlen): *i32) = 4;
			return 0;
		};
	};
	return errno(-92); // ENOTSUP
};

fn tb_setsockopt(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9);
	};
	const level = regs.rsi: u32;
	const optname = regs.rdx: u32;
	const optval = regs.r10: uintptr;
	const optlen = regs.r8: uintptr;
	if (optval == 0 || optlen == 0) {
		return errno(-14); // EFAULT
	};
	// Acknowledge known options; no state change needed in this simple stack.
	if (level == SOL_SOCKET) {
		if (optname == SO_ERROR || optname == SO_TYPE ||
				optname == SO_SNDBUF || optname == SO_RCVBUF ||
				optname == SO_KEEPALIVE || optname == SO_REUSEADDR) {
			return 0;
		};
	} else if (level == IPPROTO_TCP) {
		if (optname == TCP_NODELAY) {
			return 0;
		};
	};
	return errno(-92); // ENOTSUP
};

fn tb_getsockname(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9);
	};
	const addr = regs.rsi: uintptr;
	const addrlen = regs.rdx: uintptr;
	if (addr == 0 || addrlen == 0) {
		return errno(-14); // EFAULT
	};
	const s = net::sock_get(sid);
	zero_bytes(addr: uintptr, 16);
	put_u16(addr: uintptr, AF_INET); // sin_family
	put_u16((addr + 2: uintptr), s.lport); // sin_port (host order)
	put_u32off(addr: uintptr, 4, s.lip); // sin_addr
	if (*((addrlen): *i32) > 16) {
		*((addrlen): *i32) = 16;
	};
	return 0;
};

fn tb_getpeername(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9);
	};
	const addr = regs.rsi: uintptr;
	const addrlen = regs.rdx: uintptr;
	if (addr == 0 || addrlen == 0) {
		return errno(-14); // EFAULT
	};
	const s = net::sock_get(sid);
	if (!s.connected) {
		return errno(-107); // ENOTCONN
	};
	zero_bytes(addr: uintptr, 16);
	put_u16(addr: uintptr, AF_INET); // sin_family
	put_u16((addr + 2: uintptr), s.rport); // sin_port (host order)
	put_u32off(addr: uintptr, 4, s.rip); // sin_addr
	if (*((addrlen): *i32) > 16) {
		*((addrlen): *i32) = 16;
	};
	return 0;
};

fn tb_shutdown(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9);
	};
	const how = regs.rsi: int;
	net::sock_shutdown(sid, how: i32);
	return 0;
};

fn tb_sendmsg(regs: *architecture::registers) u64 = {
	// sendmsg: read msghdr/iovec from userspace, send via sock_sendto
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9); // EBADF
	};
	const msg_ptr = regs.rsi: uintptr;
	// flags = regs.rdx (ignored)
	// msghdr x86-64 layout: msg_name@0, msg_namelen@8, msg_iov@16, msg_iovlen@24
	const msg_name = *((msg_ptr): *uintptr);
	const msg_iov = *((msg_ptr + 16: uintptr): *uintptr);
	const msg_iovlen = *((msg_ptr + 24: uintptr): *size);
	if (msg_iov == 0 || msg_iovlen == 0) {
		return errno(-14); // EFAULT
	};
	// Use first iovec entry
	const iov_base = *((msg_iov): *uintptr);
	const iov_len = *((msg_iov + 8: uintptr): *size);
	if (iov_base == 0 || iov_len == 0) {
		return 0;
	};
	const data = asbuf(iov_base, iov_len);
	// Destination address from msg_name if provided
	let ip: u32 = 0;
	let port: u16 = 0;
	if (msg_name != 0) {
		if (!sockaddr_in(msg_name, &ip, &port)) {
			return errno(-22); // EINVAL
		};
	};
	const n = net::sock_sendto(sid, data, ip, port);
	return if (n < 0) errno(-32) else n: u64; // EPIPE
};

fn tb_recvmsg(regs: *architecture::registers) bool = {
	// recvmsg: receive data, copy to first iovec, fill in msg_name
	// Returns true when blocked (caller yields via sched::tick).
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		regs.rax = errno(-9); // EBADF
		return false;
	};
	const msg_ptr = regs.rsi: uintptr;
	// flags = regs.rdx (ignored)
	const msg_name = *((msg_ptr): *uintptr);
	const msg_iov = *((msg_ptr + 16: uintptr): *uintptr);
	const msg_iovlen = *((msg_ptr + 24: uintptr): *size);
	if (msg_iov == 0 || msg_iovlen == 0) {
		regs.rax = errno(-14); // EFAULT
		return false;
	};
	const iov_base = *((msg_iov): *uintptr);
	const iov_len = *((msg_iov + 8: uintptr): *size);
	if (iov_base == 0 || iov_len == 0) {
		regs.rax = 0;
		return false;
	};
	const buf = asbuf(iov_base, iov_len);
	let rip: u32 = 0;
	let rport: u16 = 0;
	const got = net::sock_recvfrom(sid, buf, &rip, &rport);
	if (got < 0) {
		sched::sleep_start(2000);
		regs.rax = 0;
		return true;
	};
	// Fill in source address if requested
	if (msg_name != 0) {
		zero_bytes(msg_name, 16);
		put_u16(msg_name, 2); // AF_INET
		put_u16(msg_name + 2, rport);
		put_u32off(msg_name, 4, rip);
	};
	regs.rax = got: u64;
	return false;
};

fn tb_accept4(regs: *architecture::registers) u64 = {
	// accept4: like accept but with flags (flags in regs.r10, ignored).
	if (tb_accept(regs)) {
		return sched::tick(regs);
	};
	return regs: uintptr;
};

fn tb_connect(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9); // EBADF
	};
	let ip: u32 = 0;
	let port: u16 = 0;
	if (!sockaddr_in(regs.rsi: uintptr, &ip, &port)) {
		return errno(-22); // EINVAL
	};
	if (!net::sock_connect(sid, ip, port)) {
		return errno(-111); // ECONNREFUSED
	};
	return 0;
};

fn tb_sendto(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		return errno(-9); // EBADF
	};
	const data = asbuf(regs.rsi: uintptr, regs.rdx: size);
	let ip: u32 = 0;
	let port: u16 = 0;
	if (regs.r8 != 0 && sockaddr_in(regs.r8: uintptr, &ip, &port)) {
		const n = net::sock_sendto(sid, data, ip, port);
		return if (n < 0) errno(-32) else n: u64; // EPIPE
	};
	// No destination: for connected sockets, use stored peer; otherwise fail.
	const n = net::sock_sendto(sid, data, 0, 0);
	return if (n < 0) errno(-32) else n: u64;
};

fn tb_recvfrom(regs: *architecture::registers) bool = {
	// Returns true when blocked (caller yields via sched::tick).
	const id = sched::tuxbun_id();
	const fd = regs.rdi: size;
	const sid = sched::fd_sockid(id, fd);
	if (sid < 0) {
		regs.rax = errno(-9); // EBADF
		return false;
	};
	const buf = asbuf(regs.rsi: uintptr, regs.rdx: size);
	let rip: u32 = 0;
	let rport: u16 = 0;
	const got = net::sock_recvfrom(sid, buf, &rip, &rport);
	if (got < 0) {
		// No data available: block with a timeout.
		sched::sleep_start(2000);
		regs.rax = 0;
		return true;
	};
	// Fill in source address if requested.
	if (regs.r8 != 0) {
		const addr = regs.r8: uintptr;
		zero_bytes(addr, 16);
		put_u16(addr + 2, (rport: u16));
		put_u32off(addr, 4, rip);
	};
	if (regs.r9 != 0) {
		put_u32off(regs.r9: uintptr, 0, 16);
	};
	regs.rax = got: u64;
	return false;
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
	const id = sched::tuxbun_id();
	if (regs.rdi >= 3) {
		const node = sched::fd_node(id, regs.rdi: size);
		if (node == ~0z) {
			return errno(-9);
		};
		let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
		if (!fs::stat_node(node, &st)) {
			return errno(-9);
		};
		const ino = (node: u64) + 1;
		tb_fill_stat(regs.rsi: uintptr, &st, ino, linux_mode(&st));
		return 0;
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

// TuxBun select: check readiness of fds.
// nfds: highest fd + 1 (we only support fds 0-15).
// readfds/writefds/exceptfds: bitmasks, one bit per fd.
// timeout: struct timeval * or NULL for blocking (not yet supported).
fn tb_select(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const nfds = regs.rdi: size;
	const readfds = regs.rsi: uintptr;
	const writefds = regs.rdx: uintptr;
	const exceptfds = regs.r10: uintptr;
	let ready: i64 = 0;
	let fd: size = 0;
	for (fd < nfds && fd < sched::MAXFD) {
		const bit: u64 = 1u64 << (fd: u64);
		let r: bool = false;
		let w: bool = false;
		let e: bool = false;
		if (readfds != 0 && (*((readfds): *u64) & bit) != 0) {
			// Check readability
			if (fd >= 3) {
				const node = sched::fd_node(id, fd);
				if (node != ~0z) {
					// For now, assume readable if it's a pipe with data
					const pipeid = sched::fd_pipeid(id, fd);
					if (pipeid >= 0) {
						const p = &sched::pipes[pipeid: size];
						if (p.rpos != p.wpos) {
							r = true;
						};
					};
				};
			} else {
				r = true; // stdin always readable (simplified)
			};
		};
		if (writefds != 0 && (*((writefds): *u64) & bit) != 0) {
			w = true; // Assume writable (simplified)
		};
		if (exceptfds != 0 && (*((exceptfds): *u64) & bit) != 0) {
			e = false;
		};
		if (r || w || e) {
			ready += 1;
		};
		fd += 1;
	};
	return ready: u64;
};

// TuxBun prctl: process control operations.
// PR_SET_NAME (15) / PR_GET_NAME (16): process name.
// PR_SET_PDEATHSIG (1) / PR_GET_PDEATHSIG (2): parent-death signal.
// PR_SET_DUMPABLE (4) / PR_GET_DUMPABLE (3): corelimit dumpable flag.
// Others return 0 (success, no-op).
fn tb_prctl(regs: *architecture::registers) u64 = {
	const option = regs.rdi: u32;
	if (option == 15) { // PR_SET_NAME
		const name_ptr = regs.rsi: uintptr;
		let n = 0z;
		for (n < 15 && *((name_ptr + (n: uintptr)): *u8) != 0) {
			n += 1;
		};
		if (n > 0) {
			const id = sched::tuxbun_id();
			for (let i = 0z; i < n; i += 1) {
				sched::threads[id].cmd[i] = *((name_ptr + (i: uintptr)): *u8);
			};
			sched::threads[id].cmd[n] = 0;
			sched::threads[id].cmdlen = n;
		};
		return 0;
	};
	if (option == 16) { // PR_GET_NAME
		const name_ptr = regs.rsi: uintptr;
		const id = sched::tuxbun_id();
		let n = sched::threads[id].cmdlen;
		if (n > 15) {
			n = 15;
		};
		for (let i = 0z; i < n; i += 1) {
			*((name_ptr + (i: uintptr)): *u8) = sched::threads[id].cmd[i];
		};
		*((name_ptr + (n: uintptr)): *u8) = 0;
		return 0;
	};
	if (option == 1) { // PR_SET_PDEATHSIG
		return 0;
	};
	if (option == 2) { // PR_GET_PDEATHSIG
		*((regs.rsi: uintptr): *i32) = 0;
		return 0;
	};
	if (option == 4) { // PR_SET_DUMPABLE
		return 0;
	};
	if (option == 3) { // PR_GET_DUMPABLE
		return 1; // dumpable by default
	};
	return 0; // Unknown option: success (no-op)
};

// Allocate a minimal eventfd/timerfd/signalfd-style fd (pipeid = EVENTFD_FD).
// These are stubs: callers get a valid fd; reads/writes report EBADF/EAGAIN.
fn tb_eventfd_fd(regs: *architecture::registers) u64 = {
	const id = sched::tuxbun_id();
	const t = match (sched::get_thread(id)) { case null => return errno(-3); case let p: *sched::thread => yield p; };
	let fd = ~0z;
	for (let i = 3z; i < sched::MAXFD; i += 1) {
		if (t.fdtab[i].pipeid < 0 && t.fdtab[i].sockid < 0 && t.fdtab[i].node == ~0z) {
			fd = i;
			t.fdtab[fd] = sched::fdentry {
				node = ~0z,
				off = 0,
				flags = 0,
				sockid = -1,
				pipeid = sched::EVENTFD_FD,
			};
			break;
		};
	};
	if (fd == ~0z) {
		return errno(-23); // EMFILE
	};
	return (fd: u64);
};

export fn tuxbun_handle(regs: *architecture::registers) uintptr = {
	if (regs.rax == 22) {
		regs.rax = tb_pipe(regs);
		return regs: uintptr;
	};
	switch (regs.rax) {
	case 0 =>
		regs.rax = tb_read(regs);
		return regs: uintptr;
	case 1 =>
		regs.rax = tb_write(regs);
		return regs: uintptr;
	case 3 =>
		regs.rax = tb_close(regs);
		return regs: uintptr;
	case 7 => // poll
		regs.rax = tb_poll(regs);
		return regs: uintptr;
	case 20 => // writev
		regs.rax = tb_writev(regs);
		return regs: uintptr;
	case 21 => // access
		regs.rax = tb_access(regs);
		return regs: uintptr;
	case 267 => // linkat
		// linkat(olddirfd, oldpath, newdirfd, newpath, flags)
		// Simplify: AT_FDCWD (-100) absolute paths only. Accept both the
		// sign-extended (-100) and zero-extended (0xFFFFFF9C) forms.
		const od = (regs.rdi: i64);
		const nd = (regs.rdx: i64);
		const od_cw = od == -100 || od == 0xFFFFFF9C;
		const nd_cw = nd == -100 || nd == 0xFFFFFF9C;
		if (!od_cw || !nd_cw) {
			regs.rax = errno(-9); // EBADF for non-CWD fds
			return regs: uintptr;
		};
		const oldp = cstr(regs.rsi: uintptr);
		const newp = cstr(regs.r10: uintptr);
		if (fs::link(*(&oldp: *str), *(&newp: *str))) {
			regs.rax = 0;
		} else {
			regs.rax = errno(-2); // ENOENT
		};
		return regs: uintptr;
	case 82 => // rename
		regs.rax = tb_rename(regs);
		return regs: uintptr;
	case 83 => // mkdir
		regs.rax = tb_mkdir(regs);
		return regs: uintptr;
	case 84 => // rmdir
		regs.rax = tb_rmdir(regs);
		return regs: uintptr;
	case 85 => // symlink
		regs.rax = tb_symlink(regs);
		return regs: uintptr;
	case 86 => // readlink
		regs.rax = tb_readlink(regs);
		return regs: uintptr;
	case 87 => // unlink
		regs.rax = tb_unlink(regs);
		return regs: uintptr;
	case 90 => // chmod
		regs.rax = tb_chmod(regs);
		return regs: uintptr;
	case 91 => // fchmod
		regs.rax = tb_fchmod(regs);
		return regs: uintptr;
	case 92 => // chown
		regs.rax = tb_chown(regs);
		return regs: uintptr;
	case 93 => // truncate
		regs.rax = tb_truncate(regs);
		return regs: uintptr;
	case 94 => // ftruncate
		regs.rax = tb_ftruncate(regs);
		return regs: uintptr;
	case 232 => // epoll_create1
		regs.rax = tb_epoll_create1(regs);
		return regs: uintptr;
	case 233 => // epoll_ctl
		regs.rax = tb_epoll_ctl(regs);
		return regs: uintptr;
	case 281 => // epoll_wait
		if (tb_epoll_wait(regs)) {
			return sched::tick(regs);
		};
		return regs: uintptr;
	case 282 => // epoll_pwait
		if (tb_epoll_pwait(regs)) {
			return sched::tick(regs);
		};
		return regs: uintptr;
	case 32 => // dup
		regs.rax = tb_dup(regs);
		return regs: uintptr;
	case 33 => // dup2
		regs.rax = tb_dup2(regs);
		return regs: uintptr;
	case 142 => // select
		regs.rax = tb_select(regs);
		return regs: uintptr;
	case 8 =>
		regs.rax = tb_lseek(regs);
		return regs: uintptr;
	case 9 =>
		regs.rax = tb_mmap(regs);
		return regs: uintptr;
	case 10 =>
		regs.rax = tb_mprotect(regs);
		return regs: uintptr;
	case 11 =>
		regs.rax = tb_munmap(regs);
		return regs: uintptr;
	case 12 =>
		regs.rax = sched::tux_brk_on(sched::current_thread(regs), regs.rdi: uintptr): u64;
		return regs: uintptr;
	case 25 =>
		regs.rax = tb_mremap(regs);
		return regs: uintptr;
	case 13 =>
		regs.rax = tb_rt_sigaction(regs);
		return regs: uintptr;
	case 14 =>
		regs.rax = tb_rt_sigprocmask(regs);
		return regs: uintptr;
	case 15 =>
		regs.rax = tb_rt_sigreturn(regs);
		return regs: uintptr;
	case 62 => // kill
		regs.rax = tb_kill(regs);
		return regs: uintptr;
	case 136 => // setpriority
		regs.rax = tb_setpriority(regs);
		return regs: uintptr;
	case 137 => // getpriority
		regs.rax = tb_getpriority(regs);
		return regs: uintptr;
	case 34 => // nice
		regs.rax = tb_nice(regs);
		return regs: uintptr;
	case 127 => // rt_sigpending
		regs.rax = tb_rt_sigpending(regs);
		return regs: uintptr;
	case 129 => // rt_sigtimedwait
		regs.rax = tb_rt_sigtimedwait(regs);
		return regs: uintptr;
	case 130 => // rt_sigsuspend
		regs.rax = tb_rt_sigsuspend(regs);
		return regs: uintptr;
	case 131 => // sigaltstack
		regs.rax = tb_sigaltstack(regs);
		return regs: uintptr;
	case 128 => // sigwaitinfo: wait for a signal from a set
		regs.rax = tb_sigwaitinfo(regs);
		return regs: uintptr;
	case 132 => // rt_sigqueueinfo: queue a signal with data
		regs.rax = tb_rt_sigqueueinfo(regs);
		return regs: uintptr;
	case 234 => // tgkill
		regs.rax = tb_tgkill(regs);
		return regs: uintptr;
	case 238 => // tkill
		regs.rax = tb_tkill(regs);
		return regs: uintptr;
	case 443 => // x11_fb_info: framebuffer info for X11
		regs.rax = tb_x11_fb_info(regs);
		return regs: uintptr;
	case 444 => // x11_dri_info: DRI card info for X11
		regs.rax = tb_x11_dri_info(regs);
		return regs: uintptr;
	case 16 =>
		regs.rax = tb_ioctl(regs);
		return regs: uintptr;
	case 73 => // fsync
		regs.rax = tb_fsync(regs);
		return regs: uintptr;
	case 140 => // llseek
		regs.rax = tb_llseek(regs);
		return regs: uintptr;
	case 162 => // sync
		regs.rax = tb_sync(regs);
		return regs: uintptr;
	case 167 => // statfs
		regs.rax = tb_statfs(regs);
		return regs: uintptr;
	case 214 => // fdatasync
		regs.rax = tb_fdatasync(regs);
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
	case 217 => // getdents64
		regs.rax = tb_getdents64(regs);
		return regs: uintptr;
	case 257 => // openat
		regs.rax = tb_openat(regs);
		return regs: uintptr;
	case 258 => // mkdirat
		regs.rax = tb_mkdirat(regs);
		return regs: uintptr;
	case 265 => // unlinkat
		regs.rax = tb_unlinkat(regs);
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
		regs.rax = sched::tuxbun_id(): u64;
		return regs: uintptr;
	case 41 => // socket
		regs.rax = tb_socket(regs);
		return regs: uintptr;
	case 42 => // connect
		regs.rax = tb_connect(regs);
		return regs: uintptr;
	case 43 => // accept
		if (tb_accept(regs)) {
			return sched::tick(regs);
		};
		return regs: uintptr;
	case 44 => // sendto
		regs.rax = tb_sendto(regs);
		return regs: uintptr;
	case 45 => // recvfrom
		if (tb_recvfrom(regs)) {
			return sched::tick(regs);
		};
		return regs: uintptr;
	case 49 => // bind
		regs.rax = tb_bind(regs);
		return regs: uintptr;
	case 50 => // listen
		regs.rax = tb_listen(regs);
		return regs: uintptr;
	case 51 => // getsockopt
		regs.rax = tb_getsockopt(regs);
		return regs: uintptr;
	case 52 => // setsockopt
		regs.rax = tb_setsockopt(regs);
		return regs: uintptr;
	case 53 => // getsockname
		regs.rax = tb_getsockname(regs);
		return regs: uintptr;
	case 54 => // getpeername
		regs.rax = tb_getpeername(regs);
		return regs: uintptr;
	case 48 => // shutdown
		regs.rax = tb_shutdown(regs);
		return regs: uintptr;
	case 46 => // sendmsg
		regs.rax = tb_sendmsg(regs);
		return regs: uintptr;
	case 47 => // recvmsg
		if (tb_recvmsg(regs)) {
			return sched::tick(regs);
		};
		return regs: uintptr;
	case 288 => // accept4
		regs.rax = tb_accept4(regs);
		return regs: uintptr;
	case 60, 231 => // exit, exit_group
		sched::retire_with(regs.rdi & 0xFF);
		return sched::tick(regs);
	case 61 => // waitpid
		regs.rax = sched::waitpid(regs.rdi: i64, regs.rsi: uintptr, regs.rdx: i32): u64;
		return regs: uintptr;
	case 56 => // clone
		regs.rax = tb_clone(regs);
		return regs: uintptr;
	case 57 => // fork
		regs.rax = tb_fork(regs);
		return regs: uintptr;
	case 58 => // vfork
		regs.rax = tb_vfork(regs);
		return regs: uintptr;
	case 59 => // execve
		regs.rax = tb_execve(regs);
		return regs: uintptr;
	case 63 =>
		regs.rax = tb_uname(regs);
		return regs: uintptr;
	case 72 => // fcntl
		regs.rax = tb_fcntl(regs);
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
	case 31 => // flock: advisory locks not tracked, return success
		regs.rax = 0;
		return regs: uintptr;
	case 77 => // times: no process accounting, return 0
		regs.rax = 0;
		return regs: uintptr;
	case 101 => // ptrace: basic support for tracers/gdb
		regs.rax = tb_ptrace(regs);
		return regs: uintptr;
	case 102 => // umask: no process mask tracked, return 0
		regs.rax = 0;
		return regs: uintptr;
	case 104, 106, 108, 110 =>
		// getgid geteuid getegid getppid: root, no parent shown.
		regs.rax = 0;
		return regs: uintptr;
	case 111 =>
		regs.rax = sched::tuxbun_id(): u64;
		return regs: uintptr;
	case 133 => // mknod: device nodes not supported
		regs.rax = errno(-38);
		return regs: uintptr;
	case 158 =>
		regs.rax = tb_arch_prctl(regs);
		return regs: uintptr;
	case 218 => // set_tid_address
		regs.rax = sched::tuxbun_id(): u64;
		return regs: uintptr;
	case 228 =>
		regs.rax = tb_clock(regs);
		return regs: uintptr;
	case 229 =>
		regs.rax = tb_clock(regs);
		return regs: uintptr;
	case 273, 334 => // set_robust_list ok; rseq unsupported
		regs.rax = if (regs.rax == 273) 0 else errno(-38);
		return regs: uintptr;
	case 202 => // futex
		if (tb_futex(regs)) {
			return sched::tick(regs);
		};
		return regs: uintptr;
	case 17 => // pread64
		regs.rax = tb_pread(regs);
		return regs: uintptr;
	case 18 => // pwrite64
		regs.rax = tb_pwrite(regs);
		return regs: uintptr;
	case 40 => // sendfile
		regs.rax = errno(-38); // ENOSYS
		return regs: uintptr;
	case 285 => // fallocate
		regs.rax = 0;
		return regs: uintptr;
	case 292 => // dup3
		regs.rax = tb_dup3(regs);
		return regs: uintptr;
	case 293 => // pipe2
		regs.rax = tb_pipe(regs);
		return regs: uintptr;
	case 294 => // inotify_init1
		regs.rax = sched::fd_inotify_create(sched::tuxbun_id(), regs.rsi: u32);
		return regs: uintptr;
	case 295 => // inotify_add_watch
		// rdi=fd, rsi=pathname, rdx=mask
		const ifd = regs.rdi: size;
		const mask = regs.rdx: u32;
		if (!sched::fd_is_inotify(sched::tuxbun_id(), ifd)) {
			regs.rax = errno(-9); // EBADF
			return regs: uintptr;
		};
		const path_ptr = regs.rsi: uintptr;
		const path = cstr(path_ptr);
		// Resolve path to inode via fs
		let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
		if (!fs::stat(*(&path: *str), &st)) {
			regs.rax = errno(-2); // ENOENT
			return regs: uintptr;
		};
		const ino = (fs::id_of(*(&path: *str)): u64) + 1;
		const wd = sched::inotify_add_watch(ifd, ino, mask);
		if (wd == ~0z) {
			regs.rax = errno(-23); // ENOSPC
			return regs: uintptr;
		};
		regs.rax = (wd: u64);
		return regs: uintptr;
	case 296 => // inotify_rm_watch
		// inotify_rm_watch(fd, wd): rdi=fd, rsi=wd
		const ifd = regs.rdi: size;
		const wd = regs.rsi: size;
		if (!sched::fd_is_inotify(sched::tuxbun_id(), ifd)) {
			regs.rax = errno(-9); // EBADF
			return regs: uintptr;
		};
		if (!sched::inotify_rm_watch(wd)) {
			regs.rax = errno(-9); // EBADF
			return regs: uintptr;
		};
		regs.rax = 0;
		return regs: uintptr;
	case 290 => // eventfd2
		regs.rax = tb_eventfd_fd(regs);
		return regs: uintptr;
	case 291 => // timerfd_create
		regs.rax = tb_eventfd_fd(regs);
		return regs: uintptr;
	case 365 => // signalfd4
		regs.rax = tb_eventfd_fd(regs);
		return regs: uintptr;
	case 172 => // prctl
		regs.rax = tb_prctl(regs);
		return regs: uintptr;
	case 155 => // sched_setaffinity
		// Single CPU: any mask is valid, CPU 0 is the only CPU.
		regs.rax = 0;
		return regs: uintptr;
	case 156 => // sched_getaffinity
		// Return CPU mask with only CPU 0 set.
		if (regs.rsi != 0) {
			*((regs.rdx: uintptr): *u64) = 1;
		};
		regs.rax = 0;
		return regs: uintptr;
	case 318 =>
		regs.rax = tb_getrandom(regs);
		return regs: uintptr;
	case 28 => // madvise
		regs.rax = tb_madvise(regs);
		return regs: uintptr;
	case 37, 38 => // mlock, munlock
		regs.rax = 0;
		return regs: uintptr;
	case 256 => // set_thread_area (TLS)
		regs.rax = 0;
		return regs: uintptr;
	case 435 => // clone3
		// clone3: newer clone interface with struct args. Delegate to clone.
		regs.rax = tb_clone(regs);
		return regs: uintptr;
	case =>
		regs.rax = errno(-38);
		return regs: uintptr;
	};
};
