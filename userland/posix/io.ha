// A small POSIX shim over the native file calls. The kernel hands a file over
// in one read and takes it back in one write, so open slurps a file into a
// buffer and close flushes one out. That keeps the mismatch between POSIX and
// the native interface in one place; a ported program sees the ordinary
// open/read/write/close shape.
use rt;

export def O_RDONLY: int = 0;
export def O_WRONLY: int = 1;
export def O_RDWR: int = 2;
export def O_CREAT: int = 0x40;
export def O_TRUNC: int = 0x200;

export def SEEK_SET: int = 0;
export def SEEK_CUR: int = 1;
export def SEEK_END: int = 2;

export def STDIN: int = 0;
export def STDOUT: int = 1;
export def STDERR: int = 2;

export def O_APPEND: int = 0x400;
export def O_BINARY: int = 0;

export def PROT_READ: int = 1;
export def PROT_WRITE: int = 2;
export def PROT_EXEC: int = 4;
export def MAP_SHARED: int = 1;
export def MAP_PRIVATE: int = 2;
export def MAP_FIXED: int = 0x10;
export def MAP_ANONYMOUS: int = 0x20;

export def F_SETLKW: int = 7;
export def F_RDLCK: int = 0;
export def F_WRLCK: int = 1;
export def F_UNLCK: int = 2;

export def SIGFPE: int = 8;
export def SIGHUP: int = 1;
export def SIGINT: int = 2;
export def SIGQUIT: int = 3;
export def SIGILL: int = 4;
export def SIGTRAP: int = 5;
export def SIGABRT: int = 6;
export def SIGBUS: int = 7;
export def SIGKILL: int = 9;
export def SIGUSR1: int = 10;
export def SIGSEGV: int = 11;
export def SIGUSR2: int = 12;
export def SIGPIPE: int = 13;
export def SIGTERM: int = 15;
export def SIGCHLD: int = 17;

export def SA_SIGINFO: int = 4;

export def R_OK: int = 4;
export def W_OK: int = 2;
export def X_OK: int = 1;

def NFD: int = 16;
def BUFCAP: size = 65536;

type hdr = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

fn as_slice(p: uintptr, n: size) []u8 = {
	const h = hdr { data = p, length = n, capacity = n };
	return *(&h: *[]u8);
};

let used: [NFD]bool = [false...];
let wronly: [NFD]bool = [false...];
let path: [NFD]str = [""...];
let base: [NFD]uintptr = [0...];
let length: [NFD]size = [0...];
let cursor: [NFD]size = [0...];

fn slot() int = {
	let i = 3;
	for (i < NFD && used[i]) {
		i += 1;
	};
	return if (i == NFD) -1 else i;
};

export fn open(p: str, flags: int) int = {
	if (!rt::exists(p) && (flags & O_CREAT) == 0) {
		return -1;
	};
	const i = slot();
	if (i < 0) {
		return -1;
	};
	// Sized from the file itself. A fixed cap silently truncated anything
	// bigger, which made wc under-report and grep miss the tail of a file.
	let want = rt::filesize(p);
	if (want < 1) {
		want = BUFCAP;
	} else {
		want += 1;
	};
	const mem = rt::malloc(want);
	const b = match (mem) {
	case null =>
		return -1;
	case let q: *opaque =>
		yield q: uintptr;
	};
	if (!rt::exists(p) && !rt::create(p)) {
		rt::free_(b: *opaque);
		return -1;
	};
	const j = i: size;
	used[j] = true;
	path[j] = p;
	base[j] = b;
	length[j] = 0;
	cursor[j] = 0;
	if ((flags & (O_WRONLY | O_RDWR)) != 0) {
		wronly[j] = true;
		return i;
	};
	wronly[j] = false;
	length[j] = rt::readfile(p, as_slice(b, want));
	return i;
};

export fn read(fd: int, buf: []u8) size = {
	dispatch_signals();
	if (fd == STDIN) {
		let n = 0z;
		for (n < len(buf)) {
			const c = rt::readchr();
			if (c == 0) {
				dispatch_signals();
				rt::cop();
				continue;
			};
			if (c == 3) {
				dispatch_signals();
				continue;
			};
			buf[n] = c;
			n += 1;
			if (c == ('\n': u8)) {
				break;
			};
		};
		return n;
	};
	if (fd < 0 || fd >= NFD || !used[fd: size] || wronly[fd: size]) {
		return 0;
	};
	const j = fd: size;
	let n = length[j] - cursor[j];
	if (n > len(buf)) {
		n = len(buf);
	};
	const src = as_slice(base[j] + cursor[j], n);
	for (let k = 0z; k < n; k += 1) {
		buf[k] = src[k];
	};
	cursor[j] += n;
	return n;
};

export fn write(fd: int, buf: []u8) size = {
	dispatch_signals();
	if (fd == STDOUT || fd == STDERR) {
		rt::write(buf);
		return len(buf);
	};
	if (fd < 0 || fd >= NFD || !used[fd: size] || !wronly[fd: size]) {
		return 0;
	};
	const j = fd: size;
	let n = 0z;
	for (n < len(buf) && length[j] < BUFCAP) {
		*((base[j] + length[j]): *u8) = buf[n];
		length[j] += 1;
		n += 1;
	};
	return n;
};

export fn close(fd: int) int = {
	if (fd < 0 || fd >= NFD || !used[fd: size]) {
		return -1;
	};
	const j = fd: size;
	const saved = !wronly[j]
		|| rt::writefile(path[j], as_slice(base[j], length[j])) == length[j];
	rt::free_((base[j]: *opaque));
	used[j] = false;
	return if (saved) 0 else -1;
};

export fn lseek(fd: int, off: int, whence: int) int = {
	if (fd < 0 || fd >= NFD || !used[fd: size]) {
		return -1;
	};
	const j = fd: size;
	let n = cursor[j]: int;
	if (whence == SEEK_SET) {
		n = off;
	} else if (whence == SEEK_CUR) {
		n += off;
	} else if (whence == SEEK_END) {
		n = (length[j]: int) + off;
	};
	if (n < 0) {
		n = 0;
	};
	if ((n: size) > length[j]) {
		n = length[j]: int;
	};
	cursor[j] = n: size;
	return n;
};

export fn strlen(s: *const u8) size = {
	const p = (s: uintptr): *[*]u8;
	let n = 0z;
	for (p[n] != 0) {
		n += 1;
	};
	return n;
};

export fn strcmp(a: *const u8, b: *const u8) int = {
	const pa = (a: uintptr): *[*]u8;
	const pb = (b: uintptr): *[*]u8;
	let i = 0z;
	for (pa[i] != 0 && pa[i] == pb[i]) {
		i += 1;
	};
	return (pa[i]: int) - (pb[i]: int);
};

export fn strncmp(a: *const u8, b: *const u8, n: size) int = {
	const pa = (a: uintptr): *[*]u8;
	const pb = (b: uintptr): *[*]u8;
	let i = 0z;
	for (i < n && pa[i] != 0 && pa[i] == pb[i]) {
		i += 1;
	};
	if (i == n) {
		return 0;
	};
	return (pa[i]: int) - (pb[i]: int);
};

export fn strcpy(dst: *u8, src: *const u8) *u8 = {
	const pd = (dst: uintptr): *[*]u8;
	const ps = (src: uintptr): *[*]u8;
	let i = 0z;
	for (ps[i] != 0) {
		pd[i] = ps[i];
		i += 1;
	};
	pd[i] = 0;
	return dst;
};

export fn getcwd(buf: *u8, nsize: size) *u8 = {
	const cwd = rt::getcwd();
	const cb = *(&cwd: *[]u8);
	const pb = (buf: uintptr): *[*]u8;
	let n = len(cb);
	if (n >= nsize) { n = nsize - 1; };
	for (let i = 0z; i < n; i += 1) { pb[i] = cb[i]; };
	pb[n] = 0;
	return buf;
};

export fn chdir(path: *const u8) int = {
	return if (rt::chdir(*(&path: *str))) 0 else -1;
};

export fn mkdir(path: *const u8, mode: int) int = {
	return if (rt::mkdir(*(&path: *str))) 0 else -1;
};

export fn rmdir(path: *const u8) int = {
	return if (rt::remove(*(&path: *str))) 0 else -1;
};

export fn access(path: *const u8, mode: int) int = {
	return 0;
};

export fn unlink(path: *const u8) int = {
	return if (rt::remove(*(&path: *str))) 0 else -1;
};

export fn rename(oldpath: *const u8, newpath: *const u8) int = {
	return -1;
};

// The kernel clock is /proc/uptime, a decimal count of seconds since boot.
export fn time(tloc: nullable *u64) u64 = {
	let buf: [32]u8 = [0...];
	const n = rt::readfile("/proc/uptime", buf[..]);
	let v: u64 = 0;
	for (let i = 0z; i < n; i += 1) {
		const c = buf[i];
		if (c < ('0': u8) || c > ('9': u8)) {
			break;
		};
		v = v * 10 + ((c - ('0': u8)): u64);
	};
	match (tloc) {
	case null => void;
	case let p: *u64 => *p = v;
	};
	return v;
};

export fn gettimeofday(tv: nullable *u64, tz: *opaque) int = {
	const t = time(null);
	match (tv) {
	case null => void;
	case let p: *u64 => *p = t;
	};
	return 0;
};

// --- signals ---
//
// The kernel only queues signals (the SIGPEND mask); this layer owns the
// handlers. dispatch_signals runs at read/write boundaries and in poll and
// waitpid loops, which is as prompt as a whole-file system can be. A signal
// with no handler takes its default action: the terminating ones end the
// process with the usual 128+signum status, the rest are ignored.

let sighandlers: [32]uintptr = [0...];
let sigblocked: u64 = 0;
let sigheld: u64 = 0;
let sigbusy: bool = false;
let reaped: [16]bool = [false...];

fn sig_default_kills(sig: size) bool = {
	return sig == 1 || sig == 2 || sig == 3 || sig == 6 || sig == 9
		|| sig == 10 || sig == 12 || sig == 14 || sig == 15;
};

export fn dispatch_signals() void = {
	if (sigbusy) {
		return;
	};
	sigbusy = true;
	let m = rt::sigpending() | sigheld;
	sigheld = m & sigblocked;
	m &= ~sigblocked;
	for (let sig = 1z; sig < 32; sig += 1) {
		if ((m & (1u64 << (sig: u64))) == 0) {
			continue;
		};
		const h = sighandlers[sig];
		if (h == 1) {
			continue;
		};
		if (h == 0) {
			if (sig_default_kills(sig)) {
				sigbusy = false;
				rt::exit_with(128 + sig: u64);
			};
			continue;
		};
		const f = (h: *fn(sig: int) void);
		f(sig: int);
	};
	sigbusy = false;
};

// Sleeps in the kernel until millis pass or a signal lands. Handlers run
// on the way out; the sleep itself continues to its deadline.
export fn sleep_ms(ms: u64) int = {
	let left = ms;
	for (true) {
		let rem: u64 = 0;
		const r = rt::sleep_ms_rem(left, &rem);
		if (r == 0 || left == 0) {
			return 0;
		};
		dispatch_signals();
		left = rem;
	};
};

// One kernel sleep: 0 when the time is up, -1 after a signal (handlers
// run first, remaining millis go to rem when given).
export fn nanosleep_ms(ms: u64, rem: *u64) int = {
	if (ms == 0) {
		if (rem != null) {
			*rem = 0;
		};
		return 0;
	};
	const r = rt::sleep_ms_rem(ms, rem);
	if (r == 0) {
		return 0;
	};
	dispatch_signals();
	return -1;
};

export fn pause() int = {
	_ = rt::pause();
	dispatch_signals();
	return -1;
};

export fn alarm(secs: u64) u64 = rt::alarm(secs);

export fn signal(sig: int, handler: *opaque) nullable *opaque = {
	if (sig < 1 || sig > 31) {
		return null;
	};
	const old = sighandlers[sig: size];
	sighandlers[sig: size] = handler: uintptr;
	if (old == 0) {
		return null;
	};
	return (old: *opaque);
};

export fn sigaction(sig: int, act: *opaque, oldact: *opaque) int = {
	if (sig < 1 || sig > 31) {
		return -1;
	};
	const j = sig: size;
	if (oldact != null) {
		*((oldact: uintptr): *uintptr) = sighandlers[j];
	};
	if (act != null) {
		sighandlers[j] = *((act: uintptr): *uintptr);
	};
	return 0;
};

export fn sigprocmask(how: int, set: nullable *u64, oldset: nullable *u64) int = {
	match (oldset) {
	case null => void;
	case let p: *u64 =>
		*p = sigblocked;
	};
	match (set) {
	case null => void;
	case let p: *u64 =>
		if (how == 0) {
			sigblocked |= *p;
		} else if (how == 1) {
			sigblocked &= ~*p;
		} else if (how == 2) {
			sigblocked = *p;
		} else {
			return -1;
		};
	};
	return 0;
};

export fn kill(pid: int, sig: int) int = {
	if (pid <= 0 || sig < 0 || sig > 31) {
		return -1;
	};
	if (sig == 0) {
		return if (rt::alive(pid: u64)) 0 else -1;
	};
	if (pid: u64 == rt::mypid() && sig != 9) {
		_ = rt::sigsend(pid: u64, sig: u64);
		dispatch_signals();
		return 0;
	};
	return if (rt::sigsend(pid: u64, sig: u64)) 0 else -1;
};

// execv/execvp: there is no exec that replaces this image, so the child
// runs to completion and this process leaves with its status — the same
// thing a parent sees either way, which is what callers like tcc -run and
// system() actually want. Returns -1 only when the program cannot start.
let execln: [512]u8 = [0...];

fn argv_at(argv: *const *const u8, i: size) *const u8 = {
	const arr = ((argv: uintptr) + (i * 8)): *[*]*const u8;
	return arr[0];
};

fn exec_join(path: *const u8, argv: *const *const u8) size = {
	let n = 0z;
	let first = path;
	const a0 = argv_at(argv, 0);
	if (a0 != null) {
		first = a0;
	};
	let i = 0z;
	for (true) {
		const w = if (i == 0) first else argv_at(argv, i);
		if (w == null) {
			break;
		};
		if (i > 0 && n < len(execln)) {
			execln[n] = (' ': u8);
			n += 1;
		};
		const sp = (w: uintptr): *[*]u8;
		for (let j = 0z; sp[j] != 0 && n < len(execln); j += 1) {
			execln[n] = sp[j];
			n += 1;
		};
		i += 1;
		if (i >= 32) {
			break;
		};
	};
	return n;
};

export fn execvp(path: *const u8, argv: *const *const u8) int = {
	if (path == null) {
		return -1;
	};
	const n = exec_join(path, argv);
	if (n == 0) {
		return -1;
	};
	for (let i = 0z; i < 16; i += 1) {
		reaped[i] = false;
	};
	const pid = rt::spawn_shared(*(&execln[..n]: *str));
	if (pid == ~0u64) {
		return -1;
	};
	for (rt::alive(pid)) {
		dispatch_signals();
		rt::cop();
	};
	const st = rt::status(pid);
	rt::exit_with(if (st == ~0u64) 0 else st);
};

export fn execv(path: *const u8, argv: *const *const u8) int = {
	return execvp(path, argv);
};

export fn fork() int = {
	return -1;
};

export fn waitpid(pid: int, status: nullable *int, options: int) int = {
	const nohang = (options & 1) != 0;
	if (pid > 0) {
		if (pid >= 16) {
			return -1;
		};
		for (true) {
			const st = rt::status(pid: u64);
			if (st != ~0u64) {
				match (status) {
				case null => void;
				case let p: *int =>
					*p = (st << 8): int;
				};
				reaped[(pid: size) - 1] = true;
				return pid;
			};
			if (!rt::alive(pid: u64) && nohang) {
				return 0;
			};
			if (nohang) {
				return 0;
			};
			dispatch_signals();
			rt::cop();
		};
	};
	if (pid == -1) {
		for (true) {
			for (let id = 1z; id < 16; id += 1) {
				if (reaped[id - 1]) {
					continue;
				};
				const st = rt::status(id: u64);
				if (st != ~0u64) {
					match (status) {
					case null => void;
					case let p: *int =>
						*p = (st << 8): int;
					};
					reaped[id - 1] = true;
					return id: int;
				};
			};
			if (nohang) {
				return 0;
			};
			dispatch_signals();
			rt::cop();
		};
	};
	return -1;
};

// --- poll ---

export type pollfd = struct {
	fd: int,
	events: i16,
	revents: i16,
};

export def POLLIN: i16 = 0x1;
export def POLLOUT: i16 = 0x4;
export def POLLERR: i16 = 0x8;

// Files here are buffered whole, so a regular descriptor is always ready
// to read what it holds and to take more writes. Keyboard input is the
// one real wait, and peekchr is the non-consuming look at it.
export fn poll(fds: *pollfd, nfds: size, timeout: int) int = {
	if (nfds == 0) {
		if (timeout > 0) {
			const end = rt::millis() + (timeout: u64);
			for (rt::millis() < end) {
				dispatch_signals();
				rt::cop();
			};
		};
		return 0;
	};
	const arr = (fds: uintptr): *[*]pollfd;
	const deadline = if (timeout < 0) ~0u64
	else rt::millis() + (timeout: u64);
	for (true) {
		dispatch_signals();
		let ready = 0;
		for (let i = 0z; i < nfds; i += 1) {
			arr[i].revents = 0;
			const fd = arr[i].fd;
			if (fd == 0) {
				if (rt::peekchr() != 0) {
					arr[i].revents |= POLLIN;
				};
			} else if (fd == 1 || fd == 2) {
				arr[i].revents |= POLLOUT;
			} else if (fd >= 3 && fd < NFD && used[fd: size]) {
				arr[i].revents = POLLIN | POLLOUT;
			};
			if (arr[i].revents != 0) {
				ready += 1;
			};
		};
		if (ready > 0) {
			return ready;
		};
		if (timeout == 0 || rt::millis() >= deadline) {
			return 0;
		};
		rt::cop();
	};
};

export fn pipe(fds: *int) int = {
	return -1;
};

export fn dup(fd: int) int = {
	return -1;
};

export fn dup2(oldfd: int, newfd: int) int = {
	return -1;
};

export fn fcntl(fd: int, cmd: int, arg: int) int = {
	return 0;
};

export fn fstat(fd: int, st: *opaque) int = {
	if (fd < 0 || fd >= NFD || !used[fd: size]) {
		return -1;
	};
	const j = fd: size;
	// struct stat: st_size sits at offset 48 on x86-64.
	const p = st: uintptr;
	for (let i = 0z; i < 8; i += 1) {
		*((p + 48 + (i: uintptr)): *u8) = (length[j] >> (i * 8)): u8;
	};
	return 0;
};

// tcc maps input files and anonymous scratch. A file's bytes were already
// slurped at open, so a mapping just copies them into fresh pages.
export fn mmap(addr: *opaque, nlen: size, prot: int, flags: int, fd: int, off: int) nullable *opaque = {
	let pages = (nlen + 4095z) / 4096z;
	if (pages == 0) {
		pages = 1;
	};
	const p = rt::page_alloc(pages: u64);
	if (p == 0) {
		return null;
	};
	if (fd >= 0 && fd < NFD && used[fd: size] && !wronly[fd: size]) {
		const j = fd: size;
		if (off >= 0 && (off: size) < length[j]) {
			let n = length[j] - (off: size);
			if (n > nlen) {
				n = nlen;
			};
			const src = as_slice(base[j] + (off: size), n);
			for (let i = 0z; i < n; i += 1) {
				*((p + i): *u8) = src[i];
			};
		};
	};
	return p: *opaque;
};

export fn munmap(addr: *opaque, nlen: size) int = {
	return 0;
};

export type dirent = struct {
	d_ino: u64,
	d_off: u64,
	d_reclen: u16,
	d_type: u8,
	d_name: [256]u8,
};

export type DIR = struct {
	buf: [4096]u8,
	nlen: size,
	off: size,
	ent: dirent,
};

export fn opendir(name: *const u8) nullable *DIR = {
	const mem = rt::malloc(size(DIR));
	const d = match (mem) {
	case null => return null;
	case let q: *opaque => yield q: *DIR;
	};
	d.off = 0;
	d.nlen = rt::readdir(*(&name: *str), d.buf[..]);
	return d;
};

// The kernel lists a directory as newline-separated names, so readdir just
// hands back one line at a time.
export fn readdir(dirp: *DIR) nullable *dirent = {
	if (dirp.off >= dirp.nlen) {
		return null;
	};
	const start = dirp.off;
	let i = start;
	for (i < dirp.nlen && dirp.buf[i] != ('\n': u8)) {
		i += 1;
	};
	const l = i - start;
	let k = 0z;
	for (k < l && k < 255z) {
		dirp.ent.d_name[k] = dirp.buf[start + k];
		k += 1;
	};
	dirp.ent.d_name[k] = 0;
	dirp.ent.d_ino = 0;
	dirp.ent.d_off = (i + 1): u64;
	dirp.ent.d_reclen = l: u16;
	dirp.ent.d_type = 0;
	dirp.off = if (i < dirp.nlen) i + 1 else dirp.nlen;
	return &dirp.ent;
};

export fn closedir(dirp: *DIR) int = {
	rt::free_((dirp: *opaque));
	return 0;
};
