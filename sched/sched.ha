use architecture;
use session;
use mem;
use paging;
use gfx;

def MAXTHREADS: size = 16;
export def STACK_PAGES: u64 = 4;
export def FRAME: uintptr = 176;
export def MAXFD: size = 16;

// Inotify: watches tracked by (inode, fd) -> wd. inotify_init1 returns a
// pipeid=-3 fd; add_watch/rm_watch use the wd as the fd index.
export def INOTIFY_FD: i32 = -3;
// Fake event-style fd marker (pipeid) used for eventfd/timerfd/signalfd stubs.
// Reads/writes on these fds are not meaningful; callers just need a valid fd.
export def EVENTFD_FD: i32 = -4;
export def MAXWATCH: size = 64;

export type watch_entry = struct {
	inode: u64,
	mask: u32,
	wd: size,
};

let watches: [MAXWATCH]watch_entry = [watch_entry { inode = 0, mask = 0, wd = 0 }...];
let nwatchers: size = 0;

// Find a free watch slot.
fn watch_alloc() size = {
	for (let i = 0z; i < MAXWATCH; i += 1) {
		if (watches[i].wd == 0 && watches[i].inode == 0 && watches[i].mask == 0) {
			watches[i].wd = 1; // mark used (wd starts at 1)
			watches[i].inode = ~0u64; // temporarily mark
			watches[i].mask = ~0u32;
			return i;
		};
	};
	return ~0z;
};

// Allocate an inotify instance fd (pipeid = INOTIFY_FD).
export fn fd_inotify_create(id: size, flags: u32) size = {
	const t = &threads[id];
	let fd = ~0z;
	for (let i = 3z; i < MAXFD; i += 1) {
		if (t.fdtab[i].pipeid < 0 && t.fdtab[i].sockid < 0 && t.fdtab[i].node == ~0z) {
			fd = i;
			t.fdtab[fd] = fdentry { node = ~0z, off = 0, flags = flags, sockid = -1, pipeid = INOTIFY_FD };
			return fd;
		};
	};
	return ~0z; // EMFILE
};

// Is fd an inotify instance?
export fn fd_is_inotify(id: size, fd: size) bool = {
	if (fd >= MAXFD) {
		return false;
	};
	const t = &threads[id];
	return t.fdtab[fd].pipeid == INOTIFY_FD;
};

// Add a watch on an inode. Returns wd or ~0z.
export fn inotify_add_watch(fd: size, inode: u64, mask: u32) size = {
	if (nwatchers >= MAXWATCH) {
		return ~0z;
	};
	const idx = watch_alloc();
	if (idx == ~0z) {
		return ~0z;
	};
	const wd = nwatchers + 1;
	watches[idx].wd = wd;
	watches[idx].inode = inode;
	watches[idx].mask = mask;
	nwatchers += 1;
	return wd;
};

// Remove a watch by wd.
export fn inotify_rm_watch(wd: size) bool = {
	if (wd == 0) {
		return false;
	};
	for (let i = 0z; i < MAXWATCH; i += 1) {
		if (watches[i].wd == wd) {
			watches[i].wd = 0;
			watches[i].inode = 0;
			watches[i].mask = 0;
			nwatchers -= 1;
			return true;
		};
	};
	return false;
};

// Read from an inotify fd: no events available, return 0 (EOF) so poll/epoll
// report readable but read yields empty buffer.
export fn inotify_read(fd: size, buf: []u8) i64 = {
	if (len(buf) < 16) {
		return -1;
	};
	return 0;
};

export def NOID: size = ~0z;
export def RING3_CODE: u64 = 0x1B;
export def RING3_DATA: u64 = 0x23;

// Futex wait queue: fixed set of futex addresses that threads can block on.
// FUTEX_WAIT blocks the caller on the address; FUTEX_WAKE wakes waiters.
def MAXFUTEX: size = 64;

export type futex_entry = struct {
	uaddr: uintptr,
	val: u32,
	owner: u64,
	waiters: [MAXTHREADS]size,
	nwaiters: size,
};

let futexes: [MAXFUTEX]futex_entry = [futex_entry { uaddr = 0, val = 0, owner = ~0u64, waiters = [0...], nwaiters = 0 }...];

// Find or allocate a futex entry for uaddr. Returns index or NOID.
fn futex_find(uaddr: uintptr) size = {
	for (let i = 0z; i < MAXFUTEX; i += 1) {
		if (futexes[i].uaddr == uaddr && futexes[i].nwaiters > 0) {
			return i;
		};
	};
	// Allocate a free slot
	for (let i = 0z; i < MAXFUTEX; i += 1) {
		if (futexes[i].nwaiters == 0) {
			futexes[i].uaddr = uaddr;
			futexes[i].val = 0;
			futexes[i].nwaiters = 0;
			return i;
		};
	};
	return NOID;
};

// Block the current thread on futex address uaddr, expecting value val.
// ms is the timeout in milliseconds (0 = block forever).
// Returns 0 when blocked (caller should call tick), -EAGAIN if *uaddr != val,
// -ENOMEM if no futex slot available.
export fn futex_wait(uaddr: uintptr, val: u32, ms: u64) i64 = {
	const id = current;
	// Check current value
	const cur = *((uaddr): *u32);
	if (cur != val) {
		return -11; // EAGAIN
	};
	// Register waiter
	const fi = futex_find(uaddr);
	if (fi == NOID) {
		return -12; // ENOMEM
	};
	const fe = &futexes[fi];
	if (fe.nwaiters >= MAXTHREADS) {
		return -12;
	};
	fe.waiters[fe.nwaiters] = id;
	fe.nwaiters += 1;
	fe.val = val;
	threads[id].futex_waiting = uaddr;
	// Priority inheritance: boost owner if waiter has higher priority.
	if (fe.owner != ~0u64 && threads[fe.owner].prio < threads[id].prio) {
		if (threads[fe.owner].base_prio == threads[fe.owner].prio) {
			threads[fe.owner].base_prio = threads[fe.owner].prio;
		};
		threads[fe.owner].prio = threads[id].prio;
	};
	sleep_start(ms);
	return 0;
};

// Wake up to n waiters on futex address uaddr. Returns number woken.
export fn futex_wake(uaddr: uintptr, n: u32) i64 = {
	const fi = futex_find(uaddr);
	if (fi == NOID) {
		return 0;
	};
	const fe = &futexes[fi];
	let woken: size = 0;
	let i = 0z;
	let first_woken: size = ~0z;
	for (i < fe.nwaiters && woken < (n: size)) {
		const wid = fe.waiters[i];
		finish_wait(wid, 0);
		// Restore inherited priority of woken thread.
		if (threads[wid].base_prio != threads[wid].prio) {
			threads[wid].prio = threads[wid].base_prio;
			threads[wid].base_prio = threads[wid].prio;
		};
		threads[wid].futex_waiting = ~0u64;
		// Remove from list (swap with last)
		fe.waiters[i] = fe.waiters[fe.nwaiters - 1];
		fe.nwaiters -= 1;
		woken += 1;
		if (first_woken == ~0z) {
			first_woken = wid;
		};
	};
	// The first woken thread becomes the new owner.
	if (first_woken != ~0z) {
		fe.owner = first_woken: u64;
	};
	if (fe.nwaiters == 0) {
		fe.uaddr = 0;
		fe.val = 0;
		fe.owner = ~0u64;
	};
	return (woken: i64);
};

fn slice_of(addr: uintptr, n: size) []u8 = {
	const h = hdr { data = addr, length = n, capacity = n };
	return *(&h: *[]u8);
};

type hdr = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

// TuxBun file descriptor entry: node id (~0z = unused), byte offset, flags.
// sockid >= 0 means this fd is a network socket; pipeid >= 0 means a pipe;
// node is then ignored.
export type fdentry = struct {
	node: size,
	off: u64,
	flags: u32,
	sockid: i32,
	pipeid: i32,
};

export type thread = struct {
	id: u64,
	stack: uintptr,
	kernel: uintptr,
	frame: uintptr,
	space: uintptr,
	heap: uintptr,
	heap_end: uintptr,
	fpu: uintptr,
	// Output session. Threads stay in the session they were started in.
	ses: size,
	cmd: [64]u8,
	cmdlen: size,
	redir: [128]u8,
	redirlen: size,
	rediroff: u64,
	alive: bool,
	// Set once the thread's resources have been released.
	cleaned: bool,
	// Set once a parent has reaped this dead child via waitpid.
	reaped: bool,
	// Exit code once dead: the plain code, or 128+signum when signaled
	// or faulted. Read through the STATUS syscall until the slot is reused.
	code: u64,
	// Signals sent with sigsend and not yet collected by the thread.
	sigpend: u64,
	// Slot of the thread that spawned this one, ~0u64 when none.
	parent: u64,
	// TuxBun: a Linux ELF binary. Its syscalls land in syscall/tuxbun.ha.
	tuxbun: bool,
	fsbase: u64,
	gsbase: u64,
	// Per-thread syscall entry cell: [kernel stack top, user rsp, user
	// rip, user rflags, unused, user gs base mirror]. See idt.s.
	kcell: [7]u64,
	brkbase: uintptr,
	brktop: uintptr,
	brkcur: uintptr,
	// TuxBun file descriptor table: node id, offset, flags (1=read,2=write,4=append).
	// node == NOCHILD means unused. fds 0/1/2 are pre-opened to the console.
	fdtab: [MAXFD]fdentry,
	// TuxBun: argument buffer for execve.
	tuxbun_argbuf: uintptr,
	// TuxBun: signal handling (Linux rt_sigaction/rt_sigprocmask)
	tuxbun_sighand: [32]uintptr,
	tuxbun_sigblock: u64,
	// TuxBun: saved user context for signal delivery (rt_sigreturn)
	tuxbun_saved_rip: u64,
	tuxbun_saved_rsp: u64,
	tuxbun_saved_rflags: u64,
	// TuxBun: memory mapping tracking for mprotect/munmap/mremap
	tuxbun_mmaps: [32]mmmap,
	// Scheduler priority (0 = idle, higher = more important).
	// pick_next() selects the highest-priority runnable thread.
	prio: u8,
	// Original priority before futex priority-inheritance boost.
	base_prio: u8,
	// Futex address this thread is blocked on (~0u64 if none).
	futex_waiting: u64,
};

// FPU/SSE state must survive switches; fxsave faults on unaligned buffers, so
// each area is aligned by hand. 512 bytes of state, 64 bytes of slack.
def FPU_SZ: size = 1024;
def FPU_ALIGN: uintptr = 64;

// TuxBun memory mapping entry for mprotect/munmap/mremap
export type mmmap = struct {
	addr: uintptr,
	length: size,
	prot: u32,
	flags: u32,
	valid: bool,
	node: size,
	foff: u64,
};

let fpuareas: [MAXTHREADS][FPU_SZ]u8 = [[0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...]];
let fpuready: [MAXTHREADS]bool = [false...];

// Clear CR0.EM/TS or SSE gets #UD and x87 gets #NM; enable OS SSE in CR4.
// Enable OSXSAVE (bit 18) so XSAVE/XRSTOR and AVX state management work.
export fn fpu_init() void = {
	const c0 = architecture::read_cr0();
	architecture::write_cr0((c0 & ~((1 << 2) | (1 << 3))): uintptr);
	const c4 = architecture::read_cr4();
	architecture::write_cr4((c4 | (1 << 9) | (1 << 10) | (1 << 18)): uintptr);

	// Enable AVX state in XCR0 (xsave state component bitmap).
	// XCR0 bit 1 = AVX state, bit 0 = x87 state (always enabled).
	architecture::xsetbv(0, 7);

	architecture::fpu_init(thread_fpu(0));
	fpuready[0] = true;
};

fn thread_fpu(i: size) uintptr = {
	const raw = &fpuareas[i][0]: uintptr;
	return (raw + (FPU_ALIGN - 1)) & ~(FPU_ALIGN - 1);
};

export let threads: [MAXTHREADS]thread = [thread {
	id = 0, stack = 0, kernel = 0, frame = 0,
	space = 0, heap = 0, heap_end = 0, fpu = 0, ses = 0,
	cmd = [0...], cmdlen = 0, alive = false, cleaned = false, reaped = false,
	code = 0, sigpend = 0, parent = ~0u64,
	redir = [0...], redirlen = 0, rediroff = 0,
	tuxbun = false, fsbase = 0, gsbase = 0, kcell = [0...],
	brkbase = 0, brktop = 0, brkcur = 0,
	fdtab = [fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 }...],
	tuxbun_argbuf = 0,
	tuxbun_sighand = [0...],
	tuxbun_sigblock = 0,
	tuxbun_saved_rip = 0,
	tuxbun_saved_rsp = 0,
	tuxbun_saved_rflags = 0,
	tuxbun_mmaps = [mmmap { addr = 0, length = 0, prot = 0, flags = 0, valid = false, node = 0, foff = 0 }...],
	prio = 128,
	base_prio = 128,
	futex_waiting = ~0u64,
}...];

export let nthreads: size = 0;
let current: size = 0;

// Thread owning the active syscall cell; set together with syscall_cell at
// every switch so the syscall handler can route tuxbun vs native by the real
// caller even when Hare's `current` is stale in the handler.
let syscall_thread: size = 0;

export let reap_hook: nullable *fn(id: size) void = null;
export let key_hook: nullable *fn(ch: u8, mods: u8) bool = null;

fn call_reap() void = {
	reap(threads[current].id: size);
};

fn reap(id: size) void = {
	match (reap_hook) {
	case null => void;
	case let f: *fn(id: size) void =>
		f(id);
	};
};

// Once only: a killed thread may fault before the slot is reused.
fn cleanup(id: size) void = {
	if (threads[id].cleaned) {
		return;
	};
	threads[id].cleaned = true;
	waiting[id] = false;
	waituntil[id] = 0;
	sleeping[id] = false;
	alarmat[id] = 0;
	free_user(id);
	clear_input(id);
	// Drop the thread's drawing session and tell the surface manager.
	gfxof[id] = false;
	session::exited(id, threads[id].ses);
	reap(threads[id].id: size);
};

// Reap a dead child thread: mark reaped and release its resources.
export fn reap_child(id: size) void = {
	cleanup(id);
};

fn free_user(id: size) void = {
	const t = &threads[id];
	if (t.space == 0) {
		return;
	};
	for (let i = 0u64; i < STACK_PAGES; i += 1) {
		mem::release(t.stack + (i * 4096): uintptr);
	};
	paging::space_free(t.space);
	t.stack = 0;
	t.space = 0;
	t.heap = 0;
	t.heap_end = 0;
};

export fn start() void = {
	threads[0] = thread {
		id = 0, stack = 0, kernel = 0, frame = 0,
		space = 0, heap = 0, heap_end = 0,
		fpu = thread_fpu(0), ses = 0,
		cmd = [0...], cmdlen = 0, alive = true, cleaned = false, reaped = false,
		code = 0, sigpend = 0, parent = ~0u64,
		redir = [0...], redirlen = 0, rediroff = 0,
		tuxbun = false, fsbase = 0, gsbase = 0, kcell = [0...],
		brkbase = 0, brktop = 0, brkcur = 0,
		fdtab = [fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 }...],
		tuxbun_argbuf = 0,
		tuxbun_sighand = [0...],
		tuxbun_sigblock = 0,
		tuxbun_saved_rip = 0,
		tuxbun_saved_rsp = 0,
		tuxbun_saved_rflags = 0,
		tuxbun_mmaps = [mmmap { addr = 0, length = 0, prot = 0, flags = 0, valid = false, node = 0, foff = 0 }...],
		prio = 128,
		base_prio = 128,
		futex_waiting = ~0u64,
	};
	nthreads = 1;
	current = 0;
	session::note(0);
};

export fn bind_session(id: size, wi: size) void = {
	if (id == NOID || id >= MAXTHREADS) {
		return;
	};
	// Clear the old session's foreground slot: keystrokes belong there.
	const old = threads[id].ses;
	threads[id].ses = wi;
	session::note(wi);
	if (old < MAXSES && ses_fg[old] == id) {
		ses_fg[old] = MAXSES;
	};
	if (wi < MAXSES) {
		ses_fg[wi] = id;
	};
};

// Input is filed per thread; several sessions share one keyboard.
def INQ: size = 64;
let inq: [MAXTHREADS * INQ]u8 = [0...];
let inhead: [MAXTHREADS]size = [0...];
let intail: [MAXTHREADS]size = [0...];
let incount: [MAXTHREADS]size = [0...];

// Foreground job of each session; MAXSES means the shell takes the input.
def MAXSES: size = session::MAXSESSIONS;
let ses_fg: [MAXSES]size = [MAXSES...];

// Shell that owns each session; input returns here when the job exits.
let ses_shell: [MAXSES]size = [MAXSES...];

// Ctrl-C seen in a session. pop_input does not clear it.
let ses_ctrlc: [MAXSES]bool = [false...];

// A thread with its own drawing session never falls back to the screen.
let gfxof: [MAXTHREADS]bool = [false...];

// Waiters give up their slice; bell or deadline wakes them.
let waiting: [MAXTHREADS]bool = [false...];
let waitses: [MAXTHREADS]size = [0...];
let waitexp: [MAXTHREADS]u64 = [0...];
let waituntil: [MAXTHREADS]u64 = [0...];

// Kernel sleepers (SLEEP syscall): woken by deadline or by a signal.
// The millis left ride back in the saved frame's rdx: the kernel cannot
// write a user pointer here, another thread's space may be current.
let sleeping: [MAXTHREADS]bool = [false...];
// alarm() deadlines in millis, zero when no alarm is set.
let alarmat: [MAXTHREADS]u64 = [0...];

export fn set_gfx(id: size, v: bool) void = {
	if (id < MAXTHREADS) {
		gfxof[id] = v;
	};
};

export fn is_gfx(id: size) bool = {
	return id < MAXTHREADS && gfxof[id];
};

// MAXSES means inherit the caller's session.
let spawn_ses: size = MAXSES;

export fn set_spawn_ses(wi: size) void = {
	spawn_ses = wi;
};

fn input_thread() size = {
	const wi = session::focus();
	if (wi < MAXSES) {
		const fg = ses_fg[wi];
		if (fg != MAXSES && fg < MAXTHREADS && threads[fg].alive
				&& threads[fg].ses == wi) {
			return fg;
		};
		const sh = ses_shell[wi];
		if (sh != MAXSES && sh < MAXTHREADS && threads[sh].alive
				&& threads[sh].ses == wi) {
			return sh;
		};
		for (let i = 0z; i < nthreads; i += 1) {
			if (threads[i].alive && threads[i].ses == wi) {
				return i;
			};
		};
	};
	return current;
};

export fn bind_shell(id: size, wi: size) void = {
	if (wi < MAXSES && id != NOID && id < MAXTHREADS) {
		ses_shell[wi] = id;
	};
};

// ~0 hands the keyboard back to the session shell.
export fn set_fg_current(v: u64) bool = {
	const wi = threads[current].ses;
	if (wi >= MAXSES) {
		return false;
	};
	if (v == ~0u64) {
		ses_fg[wi] = MAXSES;
	} else {
		ses_fg[wi] = v: size;
	};
	return true;
};

fn push_input(t: size, b: u8) void = {
	if (t >= MAXTHREADS || incount[t] == INQ) {
		return;
	};
	if (b == 3) {
		const s = threads[t].ses;
		if (s < MAXSES) {
			ses_ctrlc[s] = true;
		};
	};
	inq[t * INQ + intail[t]] = b;
	intail[t] = (intail[t] + 1) % INQ;
	incount[t] += 1;
};

fn pop_input() u8 = {
	if (incount[current] == 0) {
		return 0;
	};
	const b = inq[current * INQ + inhead[current]];
	inhead[current] = (inhead[current] + 1) % INQ;
	incount[current] -= 1;
	return b;
};

// File input to the thread that owned the keyboard when the key arrived.
export fn focus_thread() size = return input_thread();

export fn queue_input_to(t: size, b: u8) void = {
	if (b != 0) {
		push_input(t, b);
	};
};

export fn deliver(b: u8) u8 = {
	_ = b;
	return pop_input();
};

fn clear_input(t: size) void = {
	inhead[t] = 0;
	intail[t] = 0;
	incount[t] = 0;
};

export fn set_cmd(id: size, cmd: []u8) void = {
	if (id >= MAXTHREADS) {
		return;
	};
	let n = len(cmd);
	if (n > len(threads[id].cmd)) {
		n = len(threads[id].cmd);
	};
	for (let i = 0z; i < n; i += 1) {
		threads[id].cmd[i] = cmd[i];
	};
	threads[id].cmdlen = n;
};

// Empty path sends output back to the screen.
export fn set_redirect(id: size, path: []u8, off: u64) void = {
	if (id >= MAXTHREADS) {
		return;
	};
	threads[id].redirlen = 0;
	threads[id].rediroff = 0;
	let n = len(path);
	if (n > len(threads[id].redir)) {
		n = len(threads[id].redir);
	};
	for (let i = 0z; i < n; i += 1) {
		threads[id].redir[i] = path[i];
	};
	threads[id].redirlen = n;
	threads[id].rediroff = off;
};

export fn redirect_path(id: size) str = {
	if (id >= MAXTHREADS) {
		return "";
	};
	if (threads[id].redirlen == 0) {
		return "";
	};
	return *(&threads[id].redir[..threads[id].redirlen]: *str);
};

export fn redirect_place(id: size) u64 = {
	if (id >= MAXTHREADS) {
		return 0;
	};
	return threads[id].rediroff;
};

export fn redirect_advance(id: size, n: u64) void = {
	if (id < MAXTHREADS) {
		threads[id].rediroff += n;
	};
};

export fn current_id() size = {
	return current;
};

// Resolve the thread that owns the active syscall frame. The handler runs on
// the interrupted thread's kernel stack, so the frame pointer lies within that
// thread's stack range. Hare's global `current` can lag behind the thread the
// CPU actually switched to, which would route a TuxBun syscall to the native
// table; derive the owner from the frame instead.
export fn current_thread(regs: *architecture::registers) size = {
	const p = regs: uintptr;
	const lo = (STACK_PAGES * 4096): uintptr;
	for (let i = 0z; i < nthreads; i += 1) {
		const k = threads[i].kernel: uintptr;
		if (k != 0 && p >= (k - lo) && p < k) {
			return i;
		};
	};
	return current;
};

export fn list(buf: []u8) size = {
	let n = 0z;
	for (let i = 0z; i < nthreads; i += 1) {
		if (!threads[i].alive) {
			continue;
		};
		n += put_num(buf[n..], threads[i].id);
		if (n < len(buf)) {
			buf[n] = ' ': u8;
			n += 1;
		};
		for (let j = 0z; j < threads[i].cmdlen && n < len(buf); j += 1) {
			buf[n] = threads[i].cmd[j];
			n += 1;
		};
		if (n < len(buf)) {
			buf[n] = '\n': u8;
			n += 1;
		};
	};
	return n;
};

// A self-kill finishes after this call returns.
export fn kill(id: size) bool = {
	if (id >= nthreads || !threads[id].alive) {
		return false;
	};
	threads[id].code = 137;
	threads[id].alive = false;
	cleanup(id);
	return true;
};

fn put_num(buf: []u8, v: u64) size = {
	let tmp: [20]u8 = [0...];
	let k = len(tmp);
	if (v == 0) {
		k -= 1;
		tmp[k] = '0': u8;
	} else {
		let n = v;
		for (n > 0) {
			k -= 1;
			tmp[k] = ('0': u8) + (n % 10): u8;
			n /= 10;
		};
	};
	let out = 0z;
	for (let i = k; i < len(tmp) && out < len(buf); i += 1) {
		buf[out] = tmp[i];
		out += 1;
	};
	return out;
};

export fn count() size = nthreads;

export fn live() size = {
	let n = 0z;
	for (let i = 0z; i < nthreads; i += 1) {
		if (threads[i].alive) {
			n += 1;
		};
	};
	return n;
};

export fn running() u64 = threads[current].id;

export fn current_session() size = threads[current].ses;

export fn alive(id: size) bool = id < nthreads && threads[id].alive;

export fn retire() void = {
	retire_with(0);
};

// Leaves with an exit code the STATUS syscall can hand to a waiter. The
// code survives cleanup so a parent polling alive() can still collect it
// after the thread is reaped, until the slot is handed out again.
fn notify_parent(id: size) void = {
	const par = threads[id].parent;
	if (par != ~0u64 && par < (nthreads: u64) && (par: size) != id
			&& threads[par: size].alive) {
		_ = sigsend(par: size, 17);
	};
};

export fn retire_with(code: u64) void = {
	threads[current].code = code;
	const wi = threads[current].ses;
	threads[current].alive = false;
	if (wi < MAXSES && ses_fg[wi] == current) {
		ses_fg[wi] = MAXSES;
	};
	cleanup(current);
	notify_parent(current);
};

// Retire a specific thread by id (used for execve where old thread exits).
export fn retire_id(id: size) void = {
	if (id >= nthreads || !threads[id].alive) {
		return;
	};
	threads[id].code = 0;
	const wi = threads[id].ses;
	threads[id].alive = false;
	if (wi < MAXSES && ses_fg[wi] == id) {
		ses_fg[wi] = MAXSES;
	};
	cleanup(id);
	notify_parent(id);
};

// Per-thread argument buffer for TuxBun execve.
export fn tuxbun_argbuf(id: size) []u8 = {
	const t = &threads[id];
	if (t.tuxbun_argbuf == 0) {
		const frames = mem::frames_alloc(1);
		if (frames == 0) {
			return [0u8...];
		};
		t.tuxbun_argbuf = frames;
	};
	return slice_of(t.tuxbun_argbuf, 4096);
};
export fn status(id: size) u64 = {
	if (id >= nthreads || threads[id].alive) {
		return ~0u64;
	};
	return threads[id].code;
};

// TuxBun waitpid: wait for a child process to exit.
// pid > 0: wait for that specific child.
// pid == -1: wait for any child.
// pid == 0: wait for any child in the same process group (not implemented: any child).
// pid < -1: not implemented.
// options: WNOHANG (1) = don't block.
// Returns child pid on success, 0 if WNOHANG and no child ready, -1 on error.
export fn waitpid(pid: i64, status_ptr: uintptr, options: i32) i64 = {
	const id = current_id();
	let found: bool = false;
	let target: size = 0;
	let target_code: u64 = 0;
	let i: size = 0;
	for (i < nthreads) {
		if (threads[i].parent == (id: u64) && !threads[i].alive && !threads[i].reaped) {
			if (pid > 0 && (i: i64) != pid) {
				i += 1;
				continue;
			};
			found = true;
			target = i;
			target_code = threads[i].code;
			break;
		};
		i += 1;
	};
	if (found) {
		if (status_ptr != 0) {
			// Encode exit status: (exit_code << 8) | signal info
			*((status_ptr): *i32) = ((target_code: u32) << 8): i32;
		};
		threads[target].reaped = true;
		reap_child(target);
		return (target: i64);
	};
	if ((options & 1) != 0) {
		// WNOHANG: no child ready.
		return 0;
	};
	// Blocking not yet implemented: return EAGAIN so callers can retry.
		return -11: i64; // EAGAIN
};

// Queues a signal for a thread. Delivery is the caller's shim's business:
// the SIGPEND syscall hands the mask over and clears it.
export fn sigsend(id: size, sig: u64) bool = {
	if (id >= nthreads || !threads[id].alive || sig >= 64) {
		return false;
	};
	threads[id].sigpend |= (1u64 << sig);
	if (sleeping[id]) {
		finish_wait(id, 1);
	};
	return true;
};

export fn sig_take() u64 = {
	const m = threads[current].sigpend;
	threads[current].sigpend = 0;
	return m;
};

// The next input byte queued for whoever owns the keyboard, without
// taking it. Zero when nothing is waiting.
export fn peek_focus() u8 = {
	const t = input_thread();
	if (t < MAXTHREADS) {
		const s = threads[t].ses;
		if (s < MAXSES && ses_ctrlc[s]) {
			ses_ctrlc[s] = false;
			return 3;
		};
	};
	if (t >= MAXTHREADS || incount[t] == 0) {
		return 0;
	};
	return inq[t * INQ + inhead[t]];
};

export fn free_slot() size = {
	for (let i = 1z; i < nthreads; i += 1) {
		if (!threads[i].alive) {
			return i;
		};
	};
	if (nthreads < MAXTHREADS) {
		const id = nthreads;
		nthreads += 1;
		return id;
	};
	return NOID;
};

export fn get_thread(id: size) nullable *thread = {
	if (id >= nthreads) {
		return null;
	};
	return &threads[id];
};

export fn blank(fp: uintptr) void = {
	for (let i = 0z; i < FRAME; i += 1) {
		*((fp + (i: uintptr)): *u8) = 0;
	};
};

export fn put(fp: uintptr, off: uintptr, v: u64) void = {
	*((fp + off): *u64) = v;
};

export fn enter(id: size, stack: uintptr, fp: uintptr, space: uintptr) void = {
	clear_input(id);
	waiting[id] = false;
	waitses[id] = 0;
	waitexp[id] = 0;
	waituntil[id] = 0;
	sleeping[id] = false;
	alarmat[id] = 0;
	const save = thread_fpu(id);
	for (let i = 0z; i < FPU_SZ; i += 1) {
		*((save + (i: uintptr)): *u8) = 0;
	};
	architecture::fpu_init(save);
	// Set the session before entry: the first shell banner goes there.
	const w = if (spawn_ses < MAXSES) spawn_ses else threads[current].ses;
	threads[id] = thread {
		id = id: u64,
		stack = stack,
		kernel = stack + ((STACK_PAGES * 4096): uintptr),
		frame = fp,
		space = space,
		heap = 0,
		heap_end = 0,
		fpu = save,
		ses = w,
		cmd = [0...],
		cmdlen = 0,
		alive = true,
		cleaned = false,
		reaped = false,
		code = 0,
		sigpend = 0,
		parent = current: u64,
		redir = [0...],
		redirlen = 0,
		rediroff = 0,
		tuxbun = false, fsbase = 0, gsbase = 0, kcell = [0...],
		brkbase = 0, brktop = 0, brkcur = 0,
		fdtab = [fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 }...],
		tuxbun_argbuf = 0,
		tuxbun_sighand = [0...],
		tuxbun_sigblock = 0,
		tuxbun_saved_rip = 0,
		tuxbun_saved_rsp = 0,
		tuxbun_saved_rflags = 0,
		tuxbun_mmaps = [mmmap { addr = 0, length = 0, prot = 0, flags = 0, valid = false, node = 0, foff = 0 }...],
		prio = 128,
		base_prio = 128,
		futex_waiting = ~0u64,
	};
	threads[id].kcell[0] = threads[id].kernel;
	if (w < MAXSES) {
		ses_fg[w] = id;
	};
	session::note(w);
	spawn_ses = MAXSES;
	fpuready[id] = true;
	fd_init(id);
};

export fn spawn(entry: *fn(arg: uintptr) void, arg: uintptr) bool = {
	const id = free_slot();
	if (id == NOID) {
		return false;
	};
	const stack = mem::frames_alloc(STACK_PAGES);
	if (stack == 0) {
		return false;
	};
	const top = stack + ((STACK_PAGES * 4096): uintptr);
	const fp = top - FRAME;
	blank(fp);
	put(fp, 72, arg: u64);
	put(fp, 136, (entry: uintptr): u64);
	put(fp, 144, 0x08);
	put(fp, 152, 0x202);
	put(fp, 160, (top - 8): u64);
	put(fp, 168, 0x10);
	enter(id, stack, fp, 0);
	return true;
};

export fn spawn_user(
	entry: uintptr,
	ustack: uintptr,
	argptr: uintptr,
	arglen: size,
	space: uintptr,
	heap: uintptr,
	heap_end: uintptr,
	tuxbun: bool,
) size = {
	const id = free_slot();
	if (id == NOID) {
		return NOID;
	};
	const stack = mem::frames_alloc(STACK_PAGES);
	if (stack == 0) {
		return NOID;
	};
	const top = stack + ((STACK_PAGES * 4096): uintptr);
	const fp = top - FRAME;
	blank(fp);
	put(fp, 72, argptr: u64);
	put(fp, 80, arglen: u64);
	put(fp, 136, entry);
	put(fp, 144, RING3_CODE);
	put(fp, 152, 0x202);
	put(fp, 160, ustack);
	put(fp, 168, RING3_DATA);
	enter(id, stack, fp, space);
	// enter() rebuilds the thread struct with zeroed heap; set the
	// TuxBun heap after it so the loader's brk base survives.
	threads[id].tuxbun = tuxbun;
	threads[id].heap = heap;
	threads[id].heap_end = heap_end;
	threads[id].brkbase = heap;
	threads[id].brktop = heap;
	threads[id].brkcur = heap;
	if (tuxbun) {
		// Set FS_BASE to a mapped user stack page so glibc's stack canary
		// (fs:0x28) and TLS reads all work without extra page mappings.
		// Stack page at 0x23FE000 is mapped in every user space; write TCB
		// pointers through capp's own space (current table is the shell's).
		const fb = 0x23FE000: uintptr;
		const prev = paging::current();
		if (space != prev) {
			paging::leave(space);
		};
		for (let i = 0z; i < 4096; i += 1) {
			*((fb + (i: uintptr)): *u8) = 0;
		};
		*((fb: uintptr): *u64) = fb;        // fs:0x0 TCB self
		*((fb + 8: uintptr): *u64) = fb;    // fs:0x8 DTV ptr
		*((fb + 16: uintptr): *u64) = fb;   // fs:0x10 thread desc
		*((fb - 0x30: uintptr): *u64) = fb; // fs:-0x30 DTV entry
		*((fb - 0x50: uintptr): *u64) = fb; // fs:-0x50 DTV entry
		threads[id].fsbase = fb;
		if (space != prev) {
			paging::leave(prev);
		};
	};
	return id;
};

export fn user_alloc(pages: u64) uintptr = {
	const t = &threads[current];
	if (t.space == 0 || pages == 0) {
		return 0;
	};
	const bytes = (pages * 4096): uintptr;
	if (t.heap + bytes > t.heap_end) {
		return 0;
	};
	const base = t.heap;
	for (let i = 0u64; i < pages; i += 1) {
		const frame = mem::frames_alloc(1);
		if (frame == 0) {
			return 0;
		};
		const va = t.heap + (i * 4096): uintptr;
		paging::map_user(t.space, va: u64, frame, true);
		paging::flush(va: u64);
	};
	t.heap += bytes;
	return base;
};

// TuxBun: Linux processes enter through the syscall instruction and are
// served by syscall/tuxbun.ha instead of the native table.
export fn is_tuxbun(id: size) bool = {
	if (id == NOID || id >= MAXTHREADS) {
		return false;
	};
	return threads[id].tuxbun;
};

export fn set_tuxbun(id: size) void = {
	if (id != NOID && id < MAXTHREADS) {
		threads[id].tuxbun = true;
	};
};

// Return the stable thread id that owns the TuxBun process's fd table.
// The scheduler rotates `current` between syscalls, so current_id() is not
// stable; use the tuxbun-marked thread instead.
export fn tuxbun_id() size = {
	for (let i = 0z; i < nthreads; i += 1) {
		if (threads[i].tuxbun) {
			return i;
		};
	};
	return current;
};

export fn set_fsbase(v: u64) void = {
	threads[current].fsbase = v;
	threads[current].kcell[6] = v;
	architecture::write_msr(0xC0000100, v);
};

export fn fsbase_of() u64 = threads[current].fsbase;

export fn set_gsbase(v: u64) void = {
	threads[current].gsbase = v;
	threads[current].kcell[5] = v;
};

export fn gsbase_of() u64 = threads[current].gsbase;

// Linux brk over the same bump heap user_alloc serves: the break only
// grows through user_alloc, so a competing allocation makes it refuse.
export fn dbg_heap(id: size) uintptr = {
	if (id >= MAXTHREADS) {
		return 0;
	};
	return threads[id].heap;
};

export fn dbg_brk(id: size) uintptr = {
	if (id >= MAXTHREADS) {
		return 0;
	};
	return threads[id].brkcur;
};

export fn dbg_tid() size = {
	return tuxbun_id();
};

export fn dbg_theap(id: size) uintptr = {
	if (id >= MAXTHREADS) {
		return 0;
	};
	return threads[id].heap;
};

export fn tux_brk(addr: uintptr) uintptr = {
	return tux_brk_on(current, addr);
};

export fn tux_brk_on(id: size, addr: uintptr) uintptr = {
	const t = &threads[id];
	if (t.brkbase == 0) {
		t.brkbase = t.heap;
		t.brktop = t.heap;
		t.brkcur = t.heap;
	};
	if (addr == 0) {
		return t.brkcur;
	};
	if (addr < t.brkbase || addr > t.heap_end) {
		return t.brkcur;
	};
	const top = (addr + 4095) & ~0xFFF;
	if (top > t.brktop) {
		const npages = ((top - t.brktop) / 4096): u64;
		for (let i = 0u64; i < npages; i += 1) {
			const frame = mem::frames_alloc(1);
			if (frame == 0) {
				return t.brkcur;
			};
			const va = t.brktop + (i * 4096): uintptr;
			paging::map_user(t.space, va: u64, frame, true);
			paging::flush(va: u64);
		};
		t.brktop = top;
	};
	t.brkcur = addr;
	return t.brkcur;
};

// TuxBun file descriptor table. fds 0/1/2 are pre-opened to the console:
// 0 = read-only stdin, 1 = write-only stdout, 2 = write-only stderr.
export fn fd_init(id: size) void = {
	const t = &threads[id];
	for (let i = 0z; i < MAXFD; i += 1) {
		t.fdtab[i] = fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 };
	};
	t.fdtab[0] = fdentry { node = ~0z, off = 0, flags = 1, sockid = -1, pipeid = -1 };
	t.fdtab[1] = fdentry { node = ~0z, off = 0, flags = 2, sockid = -1, pipeid = -1 };
	t.fdtab[2] = fdentry { node = ~0z, off = 0, flags = 2, sockid = -1, pipeid = -1 };
};

// Allocate a free fd slot bound to a node. Returns ~0z when full.
export fn fd_alloc(id: size, node: size, flags: u32) size = {
	const t = &threads[id];
	for (let i = 3z; i < MAXFD; i += 1) {
		if (t.fdtab[i].sockid < 0 && t.fdtab[i].pipeid < 0 && t.fdtab[i].node == ~0z) {
			t.fdtab[i] = fdentry { node = node, off = 0, flags = flags, sockid = -1, pipeid = -1 };
			return i;
		};
	};
	return ~0z;
};

// Allocate a free fd slot bound to a socket. Returns ~0z when full.
export fn fd_alloc_socket(id: size, sockid: i32, flags: u32) size = {
	const t = &threads[id];
	for (let i = 3z; i < MAXFD; i += 1) {
		if (t.fdtab[i].sockid < 0 && t.fdtab[i].pipeid < 0 && t.fdtab[i].node == ~0z) {
			t.fdtab[i] = fdentry { node = ~0z, off = 0, flags = flags, sockid = sockid, pipeid = -1 };
			return i;
		};
	};
	return ~0z;
};

// Allocate a SPECIFIC fd slot (for dup2/dup3). Returns ~0z if slot in use or out of range.
export fn fd_alloc_at(id: size, fd: size, node: size, flags: u32) size = {
	if (fd < 3 || fd >= MAXFD) {
		return ~0z;
	};
	const t = &threads[id];
	if (t.fdtab[fd].sockid >= 0 || t.fdtab[fd].pipeid >= 0 || t.fdtab[fd].node != ~0z) {
		return ~0z;
	};
	t.fdtab[fd] = fdentry { node = node, off = 0, flags = flags, sockid = -1, pipeid = -1 };
	return fd;
};

// Allocate a SPECIFIC fd slot for a socket (for dup2/dup3). Returns ~0z if slot in use or out of range.
export fn fd_alloc_socket_at(id: size, fd: size, sockid: i32, flags: u32) size = {
	if (fd < 3 || fd >= MAXFD) {
		return ~0z;
	};
	const t = &threads[id];
	if (t.fdtab[fd].sockid >= 0 || t.fdtab[fd].pipeid >= 0 || t.fdtab[fd].node != ~0z) {
		return ~0z;
	};
	t.fdtab[fd] = fdentry { node = ~0z, off = 0, flags = flags, sockid = sockid, pipeid = -1 };
	return fd;
};

// Look up an fd entry's node id. Returns ~0z when invalid (or socket).
fn fd_node_of(id: size, fd: size) size = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return ~0z;
	};
	const e = t.fdtab[fd];
	if (e.sockid >= 0 || e.node == ~0z) {
		return ~0z;
	};
	return e.node;
};

// Look up an fd entry's socket id. Returns -1 when not a socket or invalid.
export fn fd_sockid(id: size, fd: size) i32 = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return -1;
	};
	return t.fdtab[fd].sockid;
};

export fn fd_close(id: size, fd: size) void = {
	const t = &threads[id];
	if (fd < 3 || fd >= MAXFD) {
		return;
	};
	if (t.fdtab[fd].pipeid >= 0) {
		fd_pipe_close(id, fd);
		return;
	};
	t.fdtab[fd] = fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 };
};

export fn fd_off(id: size, fd: size) u64 = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return 0;
	};
	return t.fdtab[fd].off;
};

export fn fd_set_off(id: size, fd: size, off: u64) void = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return;
	};
	t.fdtab[fd].off = off;
};

export fn fd_node(id: size, fd: size) size = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return ~0z;
	};
	if (t.fdtab[fd].sockid >= 0) {
		return ~0z;
	};
	return t.fdtab[fd].node;
};

export fn fd_flags(id: size, fd: size) u32 = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return 0;
	};
	return t.fdtab[fd].flags;
};

export fn fd_set_flags(id: size, fd: size, flags: u32) void = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return;
	};
	t.fdtab[fd].flags = flags;
};

export fn fd_pipeid(id: size, fd: size) i32 = {
	const t = &threads[id];
	if (fd >= MAXFD) {
		return -1;
	};
	return t.fdtab[fd].pipeid;
};

// TuxBun pipe support: a pipe is a pair of fds sharing a buffer.
// Pipes are unidirectional: write end writes, read end reads.
def MAXPIPE: size = 16;
def PIPE_BUF_SZ: size = 4096;

export type pipe = struct {
	used: bool,
	buf: [PIPE_BUF_SZ]u8,
	rpos: size,
	wpos: size,
	readers: u8,
	writers: u8,
};

export let pipes: [MAXPIPE]pipe = [pipe {
	used = false, rpos = 0, wpos = 0, readers = 0, writers = 0,
	buf = [0...]
}...];

// Allocate a pipe and bind its read/write ends to two new fds.
// Returns the read fd on success, ~0z on failure; write fd is read_fd + 1.
export fn fd_pipe_create(id: size, flags: u32) size = {
	const t = &threads[id];
	pipes[0] = pipe { used = true, rpos = 0, wpos = 0, readers = 1, writers = 1, buf = [0...] };
	let rf = ~0z;
	let wf = ~0z;
	for (let i = 3z; i < MAXFD; i += 1) {
		if (t.fdtab[i].pipeid < 0 && t.fdtab[i].sockid < 0 && t.fdtab[i].node == ~0z) {
			if (rf == ~0z) {
				rf = i;
				t.fdtab[i] = fdentry { node = ~0z, off = 0, flags = flags, sockid = -1, pipeid = 0 };
			} else if (wf == ~0z) {
				wf = i;
				t.fdtab[i] = fdentry { node = ~0z, off = 0, flags = flags, sockid = -1, pipeid = 0 };
				break;
			};
		};
	};
	if (rf == ~0z || wf == ~0z) {
		pipes[0].used = false;
		return ~0z; // EMFILE
	};
	return rf: size;
};

// Read from a pipe fd. Returns bytes read, or -1 if not a pipe, 0 on EOF.
export fn pipe_read(id: size, fd: size, buf: []u8) i64 = {
	const t = &threads[id];
	if (fd >= MAXFD || t.fdtab[fd].pipeid < 0) {
		return -1;
	};
	const pi = t.fdtab[fd].pipeid: size;
	const p = &pipes[pi];
	let n = 0z;
	for (n < len(buf) && p.rpos != p.wpos) {
		buf[n] = p.buf[p.rpos];
		p.rpos = (p.rpos + 1) % PIPE_BUF_SZ;
		n += 1;
	};
	if (n == 0 && p.writers == 0) {
		return 0; // EOF: all write ends closed
	};
	return (n: i64);
};

// Write to a pipe fd. Returns bytes written, or -1 if not a pipe.
export fn pipe_write(id: size, fd: size, buf: []u8) i64 = {
	const t = &threads[id];
	if (fd >= MAXFD || t.fdtab[fd].pipeid < 0) {
		return -1;
	};
	const pi = t.fdtab[fd].pipeid: size;
	const p = &pipes[pi];
	let n = 0z;
	for (n < len(buf)) {
		let sp = (PIPE_BUF_SZ + p.rpos - p.wpos - 1) % PIPE_BUF_SZ;
		if (sp == 0) {
			break; // pipe full
		};
		p.buf[p.wpos] = buf[n];
		p.wpos = (p.wpos + 1) % PIPE_BUF_SZ;
		n += 1;
	};
	return (n: i64);
};

// Close a pipe fd, decrementing reader/writer counts.
export fn fd_pipe_close(id: size, fd: size) void = {
	const t = &threads[id];
	if (fd >= MAXFD || t.fdtab[fd].pipeid < 0) {
		return;
	};
	const pi = t.fdtab[fd].pipeid: size;
	const p = &pipes[pi];
	const rflag: bool = (t.fdtab[fd].flags & 1) != 0;
	const wflag: bool = (t.fdtab[fd].flags & 2) != 0;
	if (rflag) {
		p.readers -= 1;
	};
	if (wflag) {
		p.writers -= 1;
	};
	if (p.readers == 0 && p.writers == 0) {
		p.used = false;
		p.rpos = 0;
		p.wpos = 0;
	};
	t.fdtab[fd] = fdentry { node = ~0z, off = 0, flags = 0, sockid = -1, pipeid = -1 };
};

// gfx pins these frames; process exit must not free them.
export fn surface_map(id: size) uintptr = {
	const t = &threads[current];
	const count = gfx::surface_count(id);
	if (t.space == 0 || count == 0) {
		return 0;
	};
	const bytes = (count * 4096): uintptr;
	if (t.heap + bytes > t.heap_end) {
		return 0;
	};
	const base = t.heap;
	for (let i = 0z; i < count; i += 1) {
		const frame = gfx::surface_frame(id, i);
		if (frame == 0) {
			return 0;
		};
		const va = base + ((i * 4096): uintptr);
		paging::map_user_shared(t.space, va: u64, frame);
		paging::flush(va: u64);
	};
	t.heap += bytes;
	return base;
};

export fn surface_new(w: size, h: size) size = gfx::surface_new(w, h);

export fn surface_release(id: size) bool = gfx::surface_release(id);

fn finish_wait(id: size, result: u64) void = {
	if (id >= MAXTHREADS || (!waiting[id] && !sleeping[id])) {
		return;
	};
	const was_sleeping = sleeping[id];
	waiting[id] = false;
	sleeping[id] = false;
	let rem = 0u64;
	if (was_sleeping && waituntil[id] != 0) {
		const now = architecture::millis();
		if (waituntil[id] > now) {
			rem = waituntil[id] - now;
		};
	};
	waituntil[id] = 0;
	if (threads[id].frame != 0) {
		const r = (threads[id].frame): *architecture::registers;
		r.rax = result;
		if (was_sleeping) {
			r.rdx = rem;
		};
	};
};

fn wake_expired() void = {
	const now = architecture::millis();
	for (let i = 0z; i < nthreads; i += 1) {
		if (waiting[i] && waituntil[i] != 0 && now >= waituntil[i]) {
			finish_wait(i, ~0u64);
		};
		if (sleeping[i] && waituntil[i] != 0 && now >= waituntil[i]) {
			finish_wait(i, (-110: i64): u64); // ETIMEDOUT
		};
		if (alarmat[i] != 0 && now >= alarmat[i]) {
			alarmat[i] = 0;
			_ = sigsend(i, 14);
		};
	};
};

// Starts a kernel sleep. Zero millis waits forever (pause).
export fn sleep_start(ms: u64) void = {
	const id = current;
	waiting[id] = false;
	sleeping[id] = true;
	waituntil[id] = if (ms == 0) 0 else architecture::millis() + ms;
};

// Sets the caller's alarm; returns the seconds left on the old one.
export fn alarm_set(secs: u64) u64 = {
	const id = current;
	const now = architecture::millis();
	let prev = 0u64;
	if (alarmat[id] != 0 && alarmat[id] > now) {
		prev = (alarmat[id] - now + 999) / 1000;
	};
	alarmat[id] = if (secs == 0) 0 else now + secs * 1000;
	return prev;
};

// Timeout zero waits forever.
export fn wait_start(ses: size, expected: u64, timeout: u64) void = {
	const id = current;
	waiting[id] = true;
	waitses[id] = ses;
	waitexp[id] = expected;
	waituntil[id] = if (timeout == 0) 0 else architecture::millis() + timeout;
};

// Woken threads see the generation they waited for.
export fn wake_session(ses: size) size = {
	if (ses >= MAXSES) {
		return 0;
	};
	const gen = session::generation(ses);
	let n = 0z;
	for (let i = 0z; i < nthreads; i += 1) {
		if (threads[i].alive && waiting[i] && waitses[i] == ses
				&& waitexp[i] != gen) {
			finish_wait(i, gen);
			n += 1;
		};
	};
	return n;
};

export fn session_list(buf: []u8) size = return session::list(buf);

fn pick_next() uintptr = {
	wake_expired();
	// Save the outgoing FPU state before loading the incoming one.
	if (fpuready[current]) {
		architecture::fpu_save(threads[current].fpu);
	};
	// Find the highest priority among runnable threads.
	let best_prio: u8 = 0;
	let best_count: size = 0;
	for (let i = 0z; i < nthreads; i += 1) {
		if (!threads[i].alive || waiting[i] || sleeping[i]) {
			continue;
		};
		if (threads[i].prio > best_prio) {
			best_prio = threads[i].prio;
			best_count = 1;
		} else if (threads[i].prio == best_prio) {
			best_count += 1;
		};
	};
	let next: size = current;
	if (best_count > 0) {
		// Round-robin among threads at best_prio, starting after current.
		let found: bool = false;
		for (let i = 1z; i <= nthreads && !found; i += 1) {
			const j = (current + i) % nthreads;
			if (threads[j].alive && !waiting[j] && !sleeping[j]
				&& threads[j].prio == best_prio) {
				next = j;
				found = true;
			};
		};
		if (!found) {
			// No thread at best_prio after current; take the first one.
			for (let j = 0z; j < nthreads; j += 1) {
				if (threads[j].alive && !waiting[j] && !sleeping[j]
					&& threads[j].prio == best_prio) {
					next = j;
					break;
				};
			};
		};
	};
	current = next;
	// Wake a waiter when no other thread can run.
	if (sleeping[current]) {
		finish_wait(current, 1);
	} else if (waiting[current]) {
		finish_wait(current, ~0u64);
	};
	session::set_target(threads[current].ses);
	if (fpuready[current]) {
		architecture::fpu_load(threads[current].fpu);
	};
	if (threads[current].kernel != 0) {
		architecture::set_rsp0(threads[current].kernel);
	};
	// Segment bases for the syscall entry: the kernel GS points at this
	// thread's cell, the user GS/FS come from the thread's saved values.
	threads[current].kcell[5] = threads[current].gsbase;
	threads[current].kcell[6] = threads[current].fsbase;
	architecture::syscall_cell = &threads[current].kcell[0]: uintptr;
	architecture::write_msr(0xC0000102,
		&threads[current].kcell[0]: uintptr: u64);
	architecture::write_msr(0xC0000101, threads[current].gsbase);
	architecture::write_msr(0xC0000100, threads[current].fsbase);
	const sp = threads[current].space;
	const target = if (sp == 0) paging::kernel() else sp;
	if (target != paging::current()) {
		paging::leave(target);
	};
	return threads[current].frame;
};

export fn tick(regs: *architecture::registers) uintptr = {
	threads[current].frame = regs: uintptr;
	return pick_next();
};

export fn fault_kill() uintptr = {
	threads[current].code = 139;
	threads[current].alive = false;
	cleanup(current);
	notify_parent(current);
	return pick_next();
};
