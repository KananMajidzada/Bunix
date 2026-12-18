use architecture;
use block;
use console;
use config_build;
use debug;
use fs;
use session;
use loader;
use net;
use rt;
use sched;

export def EXIT: u64 = 0;
export def WRITE: u64 = 1;
export def READFILE: u64 = 2;
export def ALLOC: u64 = 3;
export def WRITEFILE: u64 = 4;
export def READCHR: u64 = 5;
export def YIELD: u64 = 6;
export def CREATE: u64 = 7;
export def REMOVE: u64 = 8;
export def READDIR: u64 = 9;
export def HALT: u64 = 10;
export def REBOOT: u64 = 35;
export def SPAWN: u64 = 11;
export def ALIVE: u64 = 12;
export def FRESH: u64 = 13;
export def SPAWN_SHARED: u64 = 14;
export def APPEND: u64 = 15;
export def STAT: u64 = 16;
export def SCREEN: u64 = 17;
export def CHDIR: u64 = 18;
export def PWD: u64 = 19;
export def PS: u64 = 20;
export def KILL: u64 = 21;
export def READAT: u64 = 22;
export def WRITEAT: u64 = 23;
export def REDIRECT: u64 = 24;
export def PANIC: u64 = 25;
export def FAULT: u64 = 26;
export def MILLIS: u64 = 27;
export def SURFACE_NEW: u64 = 28;
export def SURFACE_MAP: u64 = 29;
export def SURFACE_RELEASE: u64 = 30;
export def WAIT: u64 = 31;
export def BELL: u64 = 32;
export def SESSIONS: u64 = 33;
export def SAMEFILE: u64 = 34;
export def SYNC: u64 = 36;
export def STATUS: u64 = 37;
export def SIGPEND: u64 = 38;
export def SYMLINK: u64 = 39;
export def CHMOD: u64 = 40;
export def PEEKIN: u64 = 41;
export def CHOWN: u64 = 42;
export def GETPID: u64 = 43;
export def SETFG: u64 = 44;
export def SLEEP: u64 = 45;
export def ALARM: u64 = 46;
export def SOCKET: u64 = 47;
export def BIND: u64 = 48;
export def LISTEN: u64 = 49;
export def ACCEPT: u64 = 50;
export def CONNECT: u64 = 51;
export def SENDTO: u64 = 52;
export def RECVFROM: u64 = 53;
export def SOCKCLOSE: u64 = 54;
export def POLLNET: u64 = 55;
export def NETINFO: u64 = 56;
export def NETSET: u64 = 57;

// Diagnostic calls need a magic word as well as the call number.
def PANIC_MAGIC: u64 = 0x42554E49;

type raw = struct {
	data: *[*]u8,
	length: size,
	capacity: size,
};

export fn init() void = {
	architecture::syscall_hook = &handle;
};

fn asstr(ptr: uintptr, n: size) str = {
	let r = raw {
		data = ptr: *[*]u8,
		length = n,
		capacity = n,
	};
	return *(&r: *str);
};

fn asbuf(ptr: uintptr, n: size) []u8 = {
	let r = raw {
		data = ptr: *[*]u8,
		length = n,
		capacity = n,
	};
	return *(&r: *[]u8);
};

fn readfile(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const dest = asbuf(regs.rdx: uintptr, regs.rcx: size);
	return fs::read(path, dest): u64;
};

fn writefile(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = asstr(regs.rdx: uintptr, regs.rcx: size);
	const b = *(&data: *[]u8);
	return fs::write_file(path, b): u64;
};

fn appendfile(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = asstr(regs.rdx: uintptr, regs.rcx: size);
	const b = *(&data: *[]u8);
	return fs::append_file(path, b): u64;
};

// mode 1 truncates the file; other nonzero modes append.
fn redirectpath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const mode = regs.rdx;
	const id = sched::current_id();
	if (len(path) == 0 || mode == 0) {
		let none: [8]u8 = [0...];
		sched::set_redirect(id, none[..0], 0);
		return 1;
	};
	const p = *(&path: *[]u8);
	if (mode == 1) {
		let empty: [8]u8 = [0...];
		fs::write_file(path, empty[..0]);
		sched::set_redirect(id, p, 0);
		return 1;
	};
	if (!fs::exists(path)) {
		fs::create(path, false);
	};
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	let place = 0u64;
	if (fs::stat(path, &st)) {
		place = st.length;
	};
	sched::set_redirect(id, p, place);
	return 1;
};

fn writeout(regs: *architecture::registers) u64 = {
	const id = sched::current_id();
	const path = sched::redirect_path(id);
	if (len(path) == 0) {
		console::write_raw(regs.rdi: uintptr, regs.rsi: size);
		return regs.rsi: u64;
	};
	const data = asbuf(regs.rdi: uintptr, regs.rsi: size);
	const n = fs::append_at(path, data, sched::redirect_place(id));
	sched::redirect_advance(id, n: u64);
	return n: u64;
};

fn createpath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	return if (fs::create(path, regs.rdx != 0)) 1 else 0;
};

fn removepath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	return if (fs::remove(path)) 1 else 0;
};

// rdx receives the size; rcx receives 1 for a directory, 0 for a file.
fn statpath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(path, &st)) {
		return 0;
	};
	*((regs.rdx: uintptr): *u64) = st.length;
	*((regs.rcx: uintptr): *u32) = if (st.isdir) 1 else 0;
	if (regs.r8 != 0) {
		*((regs.r8: uintptr): *u64) = st.mtime;
	};
	if (regs.r9 != 0) {
		*((regs.r9: uintptr): *u32) = st.mode;
	};
	return 1;
};

fn readdirpath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = fs::list_path(path);
	let n = len(data);
	if (n > (regs.rcx: size)) {
		n = regs.rcx: size;
	};
	for (let i = 0z; i < n; i += 1) {
		const p = ((regs.rdx: uintptr) + (i: uintptr)): *u8;
		*p = data[i];
	};
	return n: u64;
};

fn spawnpath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const id = loader::run_fresh(path): u64;
	inherit_redirect(id);
	return id;
};

fn spawnpath_shared(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const id = loader::run(path): u64;
	inherit_redirect(id);
	return id;
};

fn inherit_redirect(id: size) void = {
	if (id == sched::NOID) {
		return;
	};
	const path = sched::redirect_path(sched::current_id());
	if (len(path) == 0) {
		return;
	};
	let place = sched::redirect_place(sched::current_id());
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (fs::stat(path, &st)) {
		place = st.length;
	};
	sched::set_redirect(id, *(&path: *[]u8), place);
};

fn pslist(regs: *architecture::registers) u64 = {
	const n = sched::list(asbuf(regs.rdi: uintptr, regs.rsi: size));
	return n: u64;
};

fn killpid(regs: *architecture::registers) u64 = {
	// Signal zero and nine stop the thread outright. Any other signal is
	// queued for the thread's own shim to deliver or ignore.
	const sig = regs.rsi;
	if (sig != 0 && sig != 9) {
		return if (sched::sigsend(regs.rdi: size, sig)) 1 else 0;
	};
	return if (sched::kill(regs.rdi: size)) 1 else 0;
};

// ~0 means "the session this program is running in"; any other value is an
// opaque session number chosen by a compositor.
fn session_id(v: u64) size = {
	if (v == ~0u64) {
		return sched::current_session();
	};
	return v: size;
};

// A stale generation returns at once; otherwise park until bell, timeout, kill.
fn session_wait(regs: *architecture::registers) uintptr = {
	const ses = session_id(regs.rdi);
	if (ses >= session::MAXSESSIONS) {
		regs.rax = ~0u64;
		return regs: uintptr;
	};
	const gen = session::generation(ses);
	if (gen != regs.rsi) {
		regs.rax = gen;
		return regs: uintptr;
	};
	regs.rax = ~0u64;
	sched::wait_start(ses, regs.rsi, regs.rdx);
	return sched::tick(regs);
};

fn session_bell(regs: *architecture::registers) u64 = {
	const ses = session_id(regs.rdx);
	if (ses >= session::MAXSESSIONS) {
		return ~0u64;
	};
	let n = regs.rsi: size;
	if (n > session::TAGLEN) {
		n = session::TAGLEN;
	};
	const s = asstr(regs.rdi: uintptr, n);
	const tag = *(&s: *[]u8);
	const gen = session::bell(ses, tag);
	_ = sched::wake_session(ses);
	return gen;
};

fn session_records(regs: *architecture::registers) u64 = {
	return session::list(asbuf(regs.rdi: uintptr, regs.rsi: size)): u64;
};

// r8 carries the offset (fifth syscall argument).
fn readat(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const dest = asbuf(regs.rdx: uintptr, regs.rcx: size);
	return fs::read_at(path, regs.r8: u64, dest): u64;
};

fn writeat(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = asstr(regs.rdx: uintptr, regs.rcx: size);
	const b = *(&data: *[]u8);
	return fs::write_at(path, b, regs.r8: u64): u64;
};

fn changepath(regs: *architecture::registers) u64 = {
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	return if (fs::chdir(path)) 1 else 0;
};

fn cwdpath(regs: *architecture::registers) u64 = {
	const p = fs::cwd();
	const b = *(&p: *[]u8);
	const n = len(b);
	if (n > (regs.rsi: size)) {
		return 0;
	};
	for (let i = 0z; i < n; i += 1) {
		const q = ((regs.rdi: uintptr) + (i: uintptr)): *u8;
		*q = b[i];
	};
	return n: u64;
};

// rdi is millis (zero waits forever). The reply is 0 when the time is
// up, 1 when a signal woke the sleeper, with millis left in rdx.
fn sleepcall(regs: *architecture::registers) uintptr = {
	regs.rax = 0;
	sched::sleep_start(regs.rdi);
	return sched::tick(regs);
};

fn handle(regs: *architecture::registers) uintptr = {
	// TuxBun processes speak the Linux syscall ABI, not this table.
	const id = sched::current_thread(regs);
	if (config_build::tuxbun_enabled && sched::is_tuxbun(id)) {
		const switched = tuxbun_handle(regs);
		// Deliver one pending unblocked signal before returning to userspace,
		// unless tuxbun_handle already requested a context switch (exit/block).
		if (switched == regs: uintptr) {
			return tb_signal_deliver(regs): uintptr;
		};
		return switched: uintptr;
	};
	// Handle poll (7) for native processes before the switch to avoid
	// duplicate case conflict with tuxbun.ha in the same package.
	if (regs.rax == 7) { // poll
		// Minimal native poll: check pipes for readability
		const pid = sched::current_id();
		const fds = regs.rdi: uintptr;
		const nfds = regs.rsi: size;

		if (nfds == 0) {
			regs.rax = 0;
			return regs: uintptr;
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
				const pipeid = sched::fd_pipeid(pid, fd: size);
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
			};

			*((pfd + 6): *i16) = revents;
			if (revents != 0) {
				ready_count += 1;
			};
		};
		regs.rax = (ready_count: u64);
		return regs: uintptr;
	};
	switch (regs.rax) {
	case EXIT =>
		sched::retire_with(regs.rdi & 0xFF);
		return sched::tick(regs);
	case CREATE =>
		regs.rax = createpath(regs);
		return regs: uintptr;
	case REMOVE =>
		regs.rax = removepath(regs);
		return regs: uintptr;
	case READDIR =>
		regs.rax = readdirpath(regs);
		return regs: uintptr;
	case SAMEFILE =>
		const a = asstr(regs.rdi: uintptr, regs.rsi: size);
		const b = asstr(regs.rdx: uintptr, regs.rcx: size);
		regs.rax = if (fs::samefile(a, b)) 1 else 0;
		return regs: uintptr;
	case STAT =>
		regs.rax = statpath(regs);
		return regs: uintptr;
	case SCREEN =>
		*((regs.rdi: uintptr): *u32) = console::screen_rows(): u32;
		*((regs.rsi: uintptr): *u32) = console::screen_cols(): u32;
		regs.rax = 1;
		return regs: uintptr;
	case HALT =>
		_ = block::flush();
		architecture::poweroff();
	case REBOOT =>
		_ = block::flush();
		architecture::reboot();
	case SYNC =>
		regs.rax = if (block::flush()) 1 else 0;
		return regs: uintptr;
	case SPAWN =>
		regs.rax = spawnpath(regs);
		return regs: uintptr;
	case SPAWN_SHARED =>
		regs.rax = spawnpath_shared(regs);
		return regs: uintptr;
	case ALIVE =>
		regs.rax = if (sched::alive(regs.rdi: size)) 1 else 0;
		return regs: uintptr;
	case FRESH =>
		regs.rax = if (session::take_fresh()) 1 else 0;
		return regs: uintptr;
	case CHDIR =>
		regs.rax = changepath(regs);
		return regs: uintptr;
	case PWD =>
		regs.rax = cwdpath(regs);
		return regs: uintptr;
	case PS =>
		regs.rax = pslist(regs);
		return regs: uintptr;
	case KILL =>
		regs.rax = killpid(regs);
		return regs: uintptr;
	case READAT =>
		regs.rax = readat(regs);
		return regs: uintptr;
	case WRITE =>
		regs.rax = console::write(asbuf(regs.rdi: uintptr, regs.rsi: size)): u64;
		return regs: uintptr;
	case WRITEAT =>
		regs.rax = writeat(regs);
		return regs: uintptr;
	case PANIC =>
		if (regs.rdi == PANIC_MAGIC) {
			// Real fault: the panic screen gets a real register dump.
			debug::describe("Kernel Panic", "panic requested from the shell");
			_ = architecture::probe(0x100000000);
		};
		regs.rax = 0;
		return regs: uintptr;
	case FAULT =>
		if (regs.rdi == PANIC_MAGIC) {
			debug::describe("Fault", "kernel fault");
			_ = architecture::probe(0x100000000);
		};
		regs.rax = 0;
		return regs: uintptr;
	case MILLIS =>
		regs.rax = architecture::millis();
		return regs: uintptr;
	case SURFACE_NEW =>
		regs.rax = sched::surface_new(regs.rdi: size, regs.rsi: size): u64;
		return regs: uintptr;
	case SURFACE_MAP =>
		regs.rax = sched::surface_map(regs.rdi: size): u64;
		return regs: uintptr;
	case SURFACE_RELEASE =>
		regs.rax = if (sched::surface_release(regs.rdi: size)) 1 else 0;
		return regs: uintptr;
	case WAIT =>
		return session_wait(regs);
	case BELL =>
		regs.rax = session_bell(regs);
		return regs: uintptr;
	case SESSIONS =>
		regs.rax = session_records(regs);
		return regs: uintptr;
	case STATUS =>
		regs.rax = sched::status(regs.rdi: size);
		return regs: uintptr;
	case SIGPEND =>
		regs.rax = sched::sig_take();
		return regs: uintptr;
	case SYMLINK =>
		const target = asstr(regs.rdx: uintptr, regs.rcx: size);
		const linkpath = asstr(regs.rdi: uintptr, regs.rsi: size);
		regs.rax = if (fs::symlink(target, linkpath)) 1 else 0;
		return regs: uintptr;
	case CHMOD =>
		const mpath = asstr(regs.rdi: uintptr, regs.rsi: size);
		regs.rax = if (fs::chmod(mpath, regs.rdx: u32)) 1 else 0;
		return regs: uintptr;
	case CHOWN =>
		const opath = asstr(regs.rdi: uintptr, regs.rsi: size);
		regs.rax = if (fs::chown(opath, regs.rdx: u8)) 1 else 0;
		return regs: uintptr;
	case PEEKIN =>
		regs.rax = sched::peek_focus(): u64;
		return regs: uintptr;
	case GETPID =>
		regs.rax = sched::current_id(): u64;
		return regs: uintptr;
	case SETFG =>
		regs.rax = if (sched::set_fg_current(regs.rdi)) 1 else 0;
		return regs: uintptr;
	case SLEEP =>
		return sleepcall(regs);
	case ALARM =>
		regs.rax = sched::alarm_set(regs.rdi);
		return regs: uintptr;
	case SOCKET =>
		const sid = net::sock_create(regs.rdi: u8);
		regs.rax = if (sid < 0) ~0u64 else sid: u64;
		return regs: uintptr;
	case BIND =>
		regs.rax = if (net::sock_bind(regs.rdi: i32, regs.rsi: u32,
			regs.rdx: u16)) 1 else 0;
		return regs: uintptr;
	case LISTEN =>
		regs.rax = if (net::sock_listen(regs.rdi: i32, regs.rsi: u32)) 1 else 0;
		return regs: uintptr;
	case ACCEPT =>
		const aid = net::sock_accept(regs.rdi: i32);
		regs.rax = if (aid < 0) ~0u64 else aid: u64;
		return regs: uintptr;
	case CONNECT =>
		regs.rax = if (net::sock_connect(regs.rdi: i32, regs.rsi: u32,
			regs.rdx: u16)) 1 else 0;
		return regs: uintptr;
	case SENDTO =>
		const sdata = asbuf(regs.rsi: uintptr, regs.rdx: size);
		const sent = net::sock_sendto(regs.rdi: i32, sdata, regs.rcx: u32,
			regs.r8: u16);
		regs.rax = sent: u64;
		return regs: uintptr;
	case RECVFROM =>
		const rbuf = asbuf(regs.rsi: uintptr, regs.rdx: size);
		let rip: u32 = 0;
		let rport: u16 = 0;
		const got = net::sock_recvfrom(regs.rdi: i32, rbuf, &rip, &rport);
		if (regs.rcx != 0) {
			*((regs.rcx: uintptr): *u32) = rip;
		};
		if (regs.r8 != 0) {
			*((regs.r8: uintptr): *u16) = rport;
		};
		regs.rax = got: u64;
		return regs: uintptr;
	case SOCKCLOSE =>
		regs.rax = if (net::sock_close(regs.rdi: i32)) 1 else 0;
		return regs: uintptr;
	case POLLNET =>
		regs.rax = if (net::sock_poll(regs.rdi: i32, regs.rsi != 0)) 1 else 0;
		return regs: uintptr;
	case NETINFO =>
		const ibuf = asbuf(regs.rdi: uintptr, regs.rsi: size);
		net::poll();
		regs.rax = net::info_text(ibuf): u64;
		return regs: uintptr;
	case NETSET =>
		net::set_cfg(regs.rdi: u32, regs.rsi: u32, regs.rdx: u32,
			regs.rcx: u32);
		regs.rax = 1;
		return regs: uintptr;
	case 59 => // execve
		{
			const path_ptr = regs.rdi: uintptr;
			const argv_ptr = regs.rsi: uintptr;
			const envp_ptr = regs.rdx: uintptr;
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
			// Build argument string
			const argbuf = sched::tuxbun_argbuf(sched::current_id());
			let pos = 0z;
			let argc = 0z;
			for (argc < 64) {
				const p = *((argv_ptr + (argc * 8): uintptr): *uintptr);
				if (p == 0) {
					break;
				};
				argc += 1;
			};
			for (let i = 0z; i < argc; i += 1) {
				if (pos >= 4095) {
					break;
				};
				if (i > 0) {
					argbuf[pos] = ' ': u8;
					pos += 1;
				};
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
			const new_id = loader::run_with(*(&argbuf[..pos]: *str), false, true);
			if (new_id == sched::NOID) {
				regs.rax = 0xFFFFFFFFFFFFFFFE; // ENOENT
				return regs: uintptr;
			};
			regs.rax = 0;
			return sched::tick(regs);
		};
	case READCHR =>
		regs.rax = console::getch(): u64;
		return regs: uintptr;
	case =>
		regs.rax = 0xFFFFFFFFFFFFFFFF;
		return regs: uintptr;
	};
};
