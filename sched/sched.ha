use architecture;
use session;
use mem;
use paging;
use gfx;

def MAXTHREADS: size = 16;
def STACK_PAGES: u64 = 4;
def FRAME: uintptr = 176;

export def NOID: size = ~0z;

const RING3_CODE: u64 = 0x1B;
const RING3_DATA: u64 = 0x23;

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
	// Exit code once dead: the plain code, or 128+signum when signaled
	// or faulted. Read through the STATUS syscall until the slot is reused.
	code: u64,
	// Signals sent with sigsend and not yet collected by the thread.
	sigpend: u64,
	// Slot of the thread that spawned this one, ~0u64 when none.
	parent: u64,
};

// FPU/SSE state must survive switches; fxsave faults on unaligned buffers, so
// each area is aligned by hand. 512 bytes of state, 64 bytes of slack.
def FPU_SZ: size = 1024;
def FPU_ALIGN: uintptr = 64;
let fpuareas: [MAXTHREADS][FPU_SZ]u8 = [[0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...]];
let fpuready: [MAXTHREADS]bool = [false...];

// Clear CR0.EM/TS or SSE gets #UD and x87 gets #NM; enable OS SSE in CR4.
export fn fpu_init() void = {
	const c0 = architecture::read_cr0();
	architecture::write_cr0((c0 & ~((1 << 2) | (1 << 3))): uintptr);
	const c4 = architecture::read_cr4();
	architecture::write_cr4((c4 | (1 << 9) | (1 << 10)): uintptr);

	architecture::fpu_init(thread_fpu(0));
	fpuready[0] = true;
};

fn thread_fpu(i: size) uintptr = {
	const raw = &fpuareas[i][0]: uintptr;
	return (raw + (FPU_ALIGN - 1)) & ~(FPU_ALIGN - 1);
};

let threads: [MAXTHREADS]thread = [thread {
	id = 0, stack = 0, kernel = 0, frame = 0,
	space = 0, heap = 0, heap_end = 0, fpu = 0, ses = 0,
	cmd = [0...], cmdlen = 0, alive = false, cleaned = false,
	code = 0, sigpend = 0, parent = ~0u64,
	redir = [0...], redirlen = 0, rediroff = 0,
}...];

let nthreads: size = 0;
let current: size = 0;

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
let pending_free: [MAXTHREADS]bool = [false...];

fn reap_deferred() void = {
	for (let i = 1z; i < MAXTHREADS; i += 1) {
		if (pending_free[i] && i != current) {
			pending_free[i] = false;
			free_user(i);
		};
	};
};

fn cleanup(id: size, defer_user: bool) void = {
	if (threads[id].cleaned) {
		return;
	};
	threads[id].cleaned = true;
	waiting[id] = false;
	waituntil[id] = 0;
	sleeping[id] = false;
	alarmat[id] = 0;
	if (defer_user) {
		pending_free[id] = true;
	} else {
		pending_free[id] = false;
		free_user(id);
	};
	clear_input(id);
	// Drop the thread's drawing session and tell the surface manager.
	gfxof[id] = false;
	session::exited(id, threads[id].ses);
	reap(threads[id].id: size);
};

fn free_user(id: size) void = {
	const t = &threads[id];
	if (t.stack != 0) {
		mem::release_run(t.stack, STACK_PAGES);
		t.stack = 0;
		t.kernel = 0;
	};
	if (t.space != 0) {
		paging::space_free(t.space);
		t.space = 0;
	};
	t.heap = 0;
	t.heap_end = 0;
};

export fn start() void = {
	threads[0] = thread {
		id = 0, stack = 0, kernel = 0, frame = 0,
		space = 0, heap = 0, heap_end = 0,
		fpu = thread_fpu(0), ses = 0,
		cmd = [0...], cmdlen = 0, alive = true, cleaned = false,
		code = 0, sigpend = 0, parent = ~0u64,
		redir = [0...], redirlen = 0, rediroff = 0,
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
		for (let i = 1z; i < nthreads; i += 1) {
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
		if (v >= (MAXTHREADS: u64) || !threads[v: size].alive) {
			return false;
		};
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
	stir(t);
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

export fn current_space() uintptr = {
	return threads[current].space;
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
	if (id == 0 || id >= nthreads || !threads[id].alive) {
		return false;
	};
	threads[id].code = 137;
	threads[id].alive = false;
	const wi = threads[id].ses;
	if (wi < MAXSES && ses_fg[wi] == id) {
		ses_fg[wi] = MAXSES;
	};
	cleanup(id, id == current);
	return true;
};

fn under(id: size, top: size) bool = {
	let p = threads[id].parent: size;
	for (let n = 0z; n < MAXTHREADS && p != 0 && p < nthreads; n += 1) {
		if (p == top) {
			return true;
		};
		p = threads[p].parent: size;
	};
	return false;
};

export fn kill_session(ses: size) bool = {
	if (ses >= MAXSES || ses_shell[ses] == MAXSES) {
		return false;
	};
	const sh = ses_shell[ses];
	ses_shell[ses] = MAXSES;
	if (threads[sh].ses != ses) {
		return false;
	};
	for (let i = 1z; i < nthreads; i += 1) {
		if (threads[i].ses == ses && under(i, sh)) {
			kill(i);
		};
	};
	return kill(sh);
};

export fn drop_desktop(id: size) void = {
	for (let i = 1z; i < nthreads; i += 1) {
		if (gfxof[i]) {
			kill(i);
		};
	};
	for (let i = 0z; i < MAXSES; i += 1) {
		if (ses_shell[i] != MAXSES && under(ses_shell[i], id)) {
			kill_session(i);
		};
	};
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
	cleanup(current, true);
	notify_parent(current);
};

// The exit code of a dead thread, or ~0 while it runs or never existed.
export fn status(id: size) u64 = {
	if (id >= nthreads || threads[id].alive) {
		return ~0u64;
	};
	return threads[id].code;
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

fn put(fp: uintptr, off: uintptr, v: u64) void = {
	const p = (fp + off): *u64;
	*p = v;
};

fn blank(fp: uintptr) void = {
	for (let i = 0u64; i < FRAME: u64; i += 1) {
		const p = (fp + (i: uintptr)): *u8;
		*p = 0;
	};
};

fn free_slot() size = {
	reap_deferred();
	for (let i = 1z; i < nthreads; i += 1) {
		if (!threads[i].alive && !pending_free[i]) {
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

fn enter(id: size, stack: uintptr, fp: uintptr, space: uintptr) void = {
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
		code = 0,
		sigpend = 0,
		parent = current: u64,
		redir = [0...],
		redirlen = 0,
		rediroff = 0,
	};
	if (w < MAXSES) {
		ses_fg[w] = id;
	};
	session::note(w);
	spawn_ses = MAXSES;
	fpuready[id] = true;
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
	threads[id].heap = heap;
	threads[id].heap_end = heap_end;
	return id;
};

export fn user_alloc(pages: u64) uintptr = {
	const t = &threads[current];
	if (t.space == 0 || pages == 0 || t.heap > t.heap_end) {
		return 0;
	};
	const avail = t.heap_end - t.heap;
	if (pages > (avail / 4096): u64) {
		return 0;
	};
	const bytes = (pages * 4096): uintptr;
	const base = t.heap;
	for (let i = 0u64; i < pages; i += 1) {
		const frame = mem::frames_alloc(1);
		if (frame == 0) {
			for (let j = 0u64; j < i; j += 1) {
				const va = base + (j * 4096): uintptr;
				const pml4_e = *((t.space: *u64));
				const pdpt = ((pml4_e & ~0xFFF): uintptr);
				const pd = ((*(pdpt: *u64) & ~0xFFF): uintptr);
				const pd_i = (va >> 21) & 0x1FF;
				const pt = (((*((pd + pd_i * 8): *u64)) & ~0xFFF): uintptr);
				const pt_i = (va >> 12) & 0x1FF;
				const pe = (pt + pt_i * 8): *u64;
				mem::release((*pe & ~0xFFF): uintptr);
				*pe = 0;
				paging::flush(va: u64);
			};
			return 0;
		};
		architecture::store64(frame, 0, 512);
		const va = base + (i * 4096): uintptr;
		paging::map_user(t.space, va: u64, frame, true);
		paging::flush(va: u64);
	};
	t.heap += bytes;
	return base;
};

// gfx pins these frames; process exit must not free them.
export fn surface_map(id: size) uintptr = {
	const t = &threads[current];
	const count = gfx::surface_count(id);
	if (t.space == 0 || count == 0 || t.heap > t.heap_end) {
		return 0;
	};
	if (count > (t.heap_end - t.heap) / 4096) {
		return 0;
	};
	const bytes = (count * 4096): uintptr;
	const base = t.heap;
	for (let i = 0z; i < count; i += 1) {
		if (gfx::surface_frame(id, i) == 0) {
			return 0;
		};
	};
	for (let i = 0z; i < count; i += 1) {
		const frame = gfx::surface_frame(id, i);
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

fn deadline_after(delta: u64) u64 = {
	const now = architecture::millis();
	if (delta > ~0u64 - now) {
		return ~0u64;
	};
	return now + delta;
};

let quiet: [MAXTHREADS]bool = [false...];
let resting: [MAXTHREADS]bool = [false...];
let nothing = false;

fn wake_expired() void = {
	const now = architecture::millis();
	for (let i = 0z; i < nthreads; i += 1) {
		if (!threads[i].alive) {
			continue;
		};
		if (waiting[i] && waituntil[i] != 0 && now >= waituntil[i]) {
			finish_wait(i, ~0u64);
		};
		if (sleeping[i] && waituntil[i] != 0 && now >= waituntil[i]) {
			finish_wait(i, 0);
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
	waituntil[id] = if (ms == 0) 0 else deadline_after(ms);
};

// Sets the caller's alarm; returns the seconds left on the old one.
export fn alarm_set(secs: u64) u64 = {
	const id = current;
	const now = architecture::millis();
	let prev = 0u64;
	if (alarmat[id] != 0 && alarmat[id] > now) {
		prev = (alarmat[id] - now + 999) / 1000;
	};
	if (secs == 0) {
		alarmat[id] = 0;
	} else if (secs > (~0u64) / 1000) {
		alarmat[id] = ~0u64;
	} else {
		alarmat[id] = deadline_after(secs * 1000);
	};
	return prev;
};

// Timeout zero waits forever.
export fn wait_start(ses: size, expected: u64, timeout: u64) void = {
	const id = current;
	waiting[id] = true;
	waitses[id] = ses;
	waitexp[id] = expected;
	waituntil[id] = if (timeout == 0) 0 else deadline_after(timeout);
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

export fn rest() void = {
	resting[current] = quiet[current];
	quiet[current] = true;
};

export fn stir(id: size) void = {
	resting = [false...];
	if (id < MAXTHREADS) {
		quiet[id] = false;
	};
};

export fn idle() bool = nothing;

fn pick_next() uintptr = {
	wake_expired();
	// Save the outgoing FPU state before loading the incoming one.
	if (fpuready[current]) {
		architecture::fpu_save(threads[current].fpu);
	};
	let next = 0z;
	nothing = true;
	for (let i = 1z; i <= nthreads; i += 1) {
		const j = (current + i) % nthreads;
		if (threads[j].alive && !waiting[j] && !sleeping[j]
				&& !resting[j]) {
			next = j;
			nothing = false;
			break;
		};
	};
	reap_deferred();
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
	const wi = threads[current].ses;
	threads[current].alive = false;
	if (wi < MAXSES && ses_fg[wi] == current) {
		ses_fg[wi] = MAXSES;
	};
	cleanup(current, true);
	notify_parent(current);
	return pick_next();
};
