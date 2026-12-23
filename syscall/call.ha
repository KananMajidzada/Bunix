use architecture;
use block;
use console;
use debug;
use fs;
use session;
use loader;
use net;
use paging;
use rt;
use sched;

def CHUNK: size = 4096;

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
export def GETRANDOM: u64 = 58;
export def SHUTDOWN: u64 = 59;
export def RENAME: u64 = 60;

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

export fn tick(regs: *architecture::registers) uintptr = {
	net::poll();
	sched::stir(sched::NOID);
	return sched::tick(regs);
};

fn ucheck(ptr: uintptr, n: size, writable: bool) bool = {
	return paging::user_ok(sched::current_space(), ptr, n, writable);
};

fn asstr(ptr: uintptr, n: size) str = {
	if (n == 0) {
		return "";
	};
	let r = raw {
		data = ptr: *[*]u8,
		length = n,
		capacity = n,
	};
	return *(&r: *str);
};

fn asbuf(ptr: uintptr, n: size) []u8 = {
	if (n == 0) {
		return [];
	};
	let r = raw {
		data = ptr: *[*]u8,
		length = n,
		capacity = n,
	};
	return *(&r: *[]u8);
};

fn readfile(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, regs.rcx: size, true)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const dest = asbuf(regs.rdx: uintptr, regs.rcx: size);
	return fs::read(path, dest): u64;
};

fn writefile(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, regs.rcx: size, false)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = asstr(regs.rdx: uintptr, regs.rcx: size);
	const b = *(&data: *[]u8);
	return fs::write_file(path, b): u64;
};

fn appendfile(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, regs.rcx: size, false)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = asstr(regs.rdx: uintptr, regs.rcx: size);
	const b = *(&data: *[]u8);
	return fs::append_file(path, b): u64;
};

// mode 1 truncates the file; other nonzero modes append.
fn redirectpath(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return 0;
	};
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
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return 0;
	};
	const id = sched::current_id();
	const path = sched::redirect_path(id);
	if (len(path) == 0) {
		const n = regs.rsi: size;
		for (let at = 0z; at < n; at += CHUNK) {
			const k = if (n - at < CHUNK) n - at else CHUNK;
			fs::await_desktop(k);
			console::write_raw(regs.rdi: uintptr + at: uintptr, k);
		};
		return n: u64;
	};
	const data = asbuf(regs.rdi: uintptr, regs.rsi: size);
	const n = fs::append_at(path, data, sched::redirect_place(id));
	sched::redirect_advance(id, n: u64);
	return n: u64;
};

fn createpath(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	return if (fs::create(path, regs.rdx != 0)) 1 else 0;
};

fn removepath(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	return if (fs::remove(path)) 1 else 0;
};

// rdx receives the size; rcx receives 1 for a directory, 0 for a file.
fn statpath(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, 8, true)
			|| !ucheck(regs.rcx: uintptr, 4, true)) {
		return 0;
	};
	if (regs.r8 != 0 && !ucheck(regs.r8: uintptr, 8, true)) {
		return 0;
	};
	if (regs.r9 != 0 && !ucheck(regs.r9: uintptr, 4, true)) {
		return 0;
	};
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
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, regs.rcx: size, true)) {
		return 0;
	};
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
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return sched::NOID: u64;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const id = loader::run_fresh(path): u64;
	inherit_redirect(id);
	return id;
};

fn spawnpath_shared(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return sched::NOID: u64;
	};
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
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, true)) {
		return 0;
	};
	const n = sched::list(asbuf(regs.rdi: uintptr, regs.rsi: size));
	return n: u64;
};

fn killpid(regs: *architecture::registers) uintptr = {
	// Signal zero and nine stop the thread outright. Any other signal is
	// queued for the thread's own shim to deliver or ignore.
	const sig = regs.rsi;
	if (regs.rdi == 0) {
		regs.rax = 0;
		return regs: uintptr;
	};
	if (sig != 0 && sig != 9) {
		regs.rax = if (sched::sigsend(regs.rdi: size, sig)) 1 else 0;
		return regs: uintptr;
	};
	if (regs.rdi: size == sched::current_id()) {
		sched::retire_with(137);
		return sched::tick(regs);
	};
	regs.rax = if (sched::kill(regs.rdi: size)) 1 else 0;
	return regs: uintptr;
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
	if (!ucheck(regs.rdi: uintptr, n, false)) {
		return ~0u64;
	};
	const s = asstr(regs.rdi: uintptr, n);
	const tag = *(&s: *[]u8);
	const gen = session::bell(ses, tag);
	_ = sched::wake_session(ses);
	return gen;
};

fn session_records(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, true)) {
		return 0;
	};
	return session::list(asbuf(regs.rdi: uintptr, regs.rsi: size)): u64;
};

// r8 carries the offset (fifth syscall argument).
fn readat(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, regs.rcx: size, true)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const dest = asbuf(regs.rdx: uintptr, regs.rcx: size);
	return fs::read_at(path, regs.r8: u64, dest): u64;
};

fn writeat(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
			|| !ucheck(regs.rdx: uintptr, regs.rcx: size, false)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	const data = asstr(regs.rdx: uintptr, regs.rcx: size);
	const b = *(&data: *[]u8);
	return fs::write_at(path, b, regs.r8: u64): u64;
};

fn changepath(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
		return 0;
	};
	const path = asstr(regs.rdi: uintptr, regs.rsi: size);
	return if (fs::chdir(path)) 1 else 0;
};

fn cwdpath(regs: *architecture::registers) u64 = {
	if (!ucheck(regs.rdi: uintptr, regs.rsi: size, true)) {
		return 0;
	};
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
	const nr = regs.rax;
	const id = sched::current_id();
	if (nr == YIELD && (regs.cs & 3) != 0) {
		sched::rest();
		return sched::tick(regs);
	};
	const frame = call(regs);
	if (!idle_poll(nr, regs.rax)) {
		sched::stir(id);
	};
	return frame;
};

fn idle_poll(nr: u64, ret: u64) bool = {
	switch (nr) {
	case READCHR, PEEKIN, FRESH, READFILE, READAT =>
		return ret == 0;
	case ALIVE =>
		return ret != 0;
	case MILLIS =>
		return true;
	case =>
		return false;
	};
};

fn call(regs: *architecture::registers) uintptr = {
	switch (regs.rax) {
	case EXIT =>
		sched::retire_with(regs.rdi & 0xFF);
		return sched::tick(regs);
	case WRITE =>
		regs.rax = writeout(regs);
		return regs: uintptr;
	case READFILE =>
		regs.rax = readfile(regs);
		return regs: uintptr;
	case ALLOC =>
		regs.rax = sched::user_alloc(regs.rdi);
		return regs: uintptr;
	case WRITEFILE =>
		regs.rax = writefile(regs);
		return regs: uintptr;
	case APPEND =>
		regs.rax = appendfile(regs);
		return regs: uintptr;
	case REDIRECT =>
		regs.rax = redirectpath(regs);
		return regs: uintptr;
	case READCHR =>
		// Input was routed when it arrived; late readers do not steal it.
		regs.rax = sched::deliver(console::pollch()): u64;
		return regs: uintptr;
	case YIELD =>
		regs.rax = 0;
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
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
				|| !ucheck(regs.rdx: uintptr, regs.rcx: size, false)) {
			regs.rax = 0;
			return regs: uintptr;
		};
		const a = asstr(regs.rdi: uintptr, regs.rsi: size);
		const b = asstr(regs.rdx: uintptr, regs.rcx: size);
		regs.rax = if (fs::samefile(a, b)) 1 else 0;
		return regs: uintptr;
	case RENAME =>
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
				|| !ucheck(regs.rdx: uintptr, regs.rcx: size, false)) {
			regs.rax = 0;
			return regs: uintptr;
		};
		const from = asstr(regs.rdi: uintptr, regs.rsi: size);
		const to = asstr(regs.rdx: uintptr, regs.rcx: size);
		regs.rax = if (fs::rename(from, to)) 1 else 0;
		return regs: uintptr;
	case STAT =>
		regs.rax = statpath(regs);
		return regs: uintptr;
	case SCREEN =>
		if (!ucheck(regs.rdi: uintptr, 4, true)
				|| !ucheck(regs.rsi: uintptr, 4, true)) {
			regs.rax = 0;
			return regs: uintptr;
		};
		let rows = console::screen_rows();
		let cols = console::screen_cols();
		session::text_size(sched::current_session(), &rows, &cols);
		*((regs.rdi: uintptr): *u32) = rows: u32;
		*((regs.rsi: uintptr): *u32) = cols: u32;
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
		return killpid(regs);
	case READAT =>
		regs.rax = readat(regs);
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
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)
				|| !ucheck(regs.rdx: uintptr, regs.rcx: size, false)) {
			regs.rax = 0;
			return regs: uintptr;
		};
		const target = asstr(regs.rdx: uintptr, regs.rcx: size);
		const linkpath = asstr(regs.rdi: uintptr, regs.rsi: size);
		regs.rax = if (fs::symlink(target, linkpath)) 1 else 0;
		return regs: uintptr;
	case CHMOD =>
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
			regs.rax = 0;
			return regs: uintptr;
		};
		const mpath = asstr(regs.rdi: uintptr, regs.rsi: size);
		regs.rax = if (fs::chmod(mpath, regs.rdx: u32)) 1 else 0;
		return regs: uintptr;
	case CHOWN =>
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, false)) {
			regs.rax = 0;
			return regs: uintptr;
		};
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
		if (!ucheck(regs.rsi: uintptr, regs.rdx: size, false)) {
			regs.rax = 0xFFFFFFFFFFFFFFFF;
			return regs: uintptr;
		};
		const sdata = asbuf(regs.rsi: uintptr, regs.rdx: size);
		const sent = net::sock_sendto(regs.rdi: i32, sdata, regs.rcx: u32,
			regs.r8: u16);
		regs.rax = sent: u64;
		return regs: uintptr;
	case RECVFROM =>
		if (!ucheck(regs.rsi: uintptr, regs.rdx: size, true)
				|| (regs.rcx != 0 && !ucheck(regs.rcx: uintptr, 4, true))
				|| (regs.r8 != 0 && !ucheck(regs.r8: uintptr, 2, true))) {
			regs.rax = 0xFFFFFFFFFFFFFFFF;
			return regs: uintptr;
		};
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
	case SHUTDOWN =>
		regs.rax = if (net::sock_shutdown(regs.rdi: i32, regs.rsi)) 1 else 0;
		return regs: uintptr;
	case POLLNET =>
		regs.rax = if (net::sock_poll(regs.rdi: i32, regs.rsi != 0)) 1 else 0;
		return regs: uintptr;
	case NETINFO =>
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, true)) {
			regs.rax = 0;
			return regs: uintptr;
		};
		const ibuf = asbuf(regs.rdi: uintptr, regs.rsi: size);
		net::poll();
		regs.rax = net::info_text(ibuf): u64;
		return regs: uintptr;
	case NETSET =>
		net::set_cfg(regs.rdi: u32, regs.rsi: u32, regs.rdx: u32,
			regs.rcx: u32);
		regs.rax = 1;
		return regs: uintptr;
	case GETRANDOM =>
		if (!ucheck(regs.rdi: uintptr, regs.rsi: size, true)) {
			regs.rax = 0xFFFFFFFFFFFFFFFF;
			return regs: uintptr;
		};
		const buf = asbuf(regs.rdi: uintptr, regs.rsi: size);
		if (!rt::getrandom(buf)) {
			regs.rax = 0xFFFFFFFFFFFFFFFF;
			return regs: uintptr;
		};
		regs.rax = regs.rsi: u64;
		return regs: uintptr;
	case =>
		regs.rax = 0xFFFFFFFFFFFFFFFF;
		return regs: uintptr;
	};
};
