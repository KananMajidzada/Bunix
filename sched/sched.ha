use architecture;
use session;
use mem;
use paging;
use gfx;

// The window manager, a shell for every terminal, and a program started from
// each of them can all be alive at once. Eight slots ran out as soon as the
// desktop filled up, which left the last shell unable to start anything.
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
	// The terminal session this thread's output belongs to. A thread keeps to
	// the session it was started in, so a program left running in one session
	// does not paint over another one that is merely being looked at.
	ses: size,
	// The command the thread was started with, so that ps can say what it
	// is doing.
	cmd: [64]u8,
	cmdlen: size,
	// The file the output of this thread goes to, when it has been sent to
	// one instead of the screen, and where in that file the next piece of
	// output goes.
	redir: [128]u8,
	redirlen: size,
	rediroff: u64,
	alive: bool,
	// Whether what the thread was using has been given back already, so
	// that it is not given back twice.
	cleaned: bool,
};

// Where the FPU and SSE state of each thread is parked across a switch. The
// x86-64 syscall convention returns doubles in the SSE registers, so a ported
// compiler needs them across every switch.
//
// fxsave refuses a buffer that is not aligned, raising a general protection
// fault with no faulting address. Where an array lands in .bss depends on
// whatever else happens to be there, so the address cannot be relied on to be
// aligned and is rounded up instead. The state is 512 bytes and the worst
// rounding gives up 63, hence the roomier slot.
def FPU_SZ: size = 1024;
def FPU_ALIGN: uintptr = 64;
let fpuareas: [MAXTHREADS][FPU_SZ]u8 = [[0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...]];
let fpuready: [MAXTHREADS]bool = [false...];

// Turns on the FPU and SSE for the whole machine and gives this thread a clean
// set of registers. CR0.EM must be clear or SSE raises #UD, CR0.TS must be
// clear or every x87 instruction raises #NM, and CR4 has to say that the OS
// handles SSE and the legacy area.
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
	redir = [0...], redirlen = 0, rediroff = 0,
}...];

let nthreads: size = 0;
let current: size = 0;

// Called when a thread dies, so modules can drop its per-process state.
export let reap_hook: nullable *fn(id: size) void = null;

fn call_reap() void = {
	reap(threads[current].id: size);
};

// Tells the modules that a thread has gone, so that they can let go of what
// was its own.
fn reap(id: size) void = {
	match (reap_hook) {
	case null => void;
	case let f: *fn(id: size) void =>
		f(id);
	};
};

// Gives back what a dead thread was using. It is only done once, so that a
// thread that is killed and then faults does not have its space freed twice.
fn cleanup(id: size) void = {
	if (threads[id].cleaned) {
		return;
	};
	threads[id].cleaned = true;
	waiting[id] = false;
	waituntil[id] = 0;
	free_user(id);
	clear_input(id);
	// A drawing session made for this thread has nothing left to draw into it,
	// so it goes the way the thread does. Whoever manages surfaces for the
	// session hears about it here, however the thread ended.
	gfxof[id] = false;
	session::exited(id, threads[id].ses);
	reap(threads[id].id: size);
};

// Returns a dead user thread's kernel stack, heap, address space, and all
// frames mapped into it. Kernel threads (space == 0) are left alone.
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
		cmd = [0...], cmdlen = 0, alive = true, cleaned = false,
		redir = [0...], redirlen = 0, rediroff = 0,
	};
	nthreads = 1;
	current = 0;
	session::note(0);
};

// Points a thread that has just been created at a particular session, for a
// shell started to serve a newly opened terminal.
export fn bind_session(id: size, wi: size) void = {
	if (id == NOID || id >= MAXTHREADS) {
		return;
	};
	// The thread was entered in the session of whoever started it, which is
	// not the session it is being sent to. Leaving the foreground record
	// pointing at it would make that session hand its keystrokes to a
	// process belonging to another one.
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

// Keystrokes waiting for each thread. Every terminal session has a shell of its
// own, and they all read the same keyboard, so a byte has to be filed against
// the thread that is meant to receive it rather than handed to whichever one the
// scheduler happens to be running.
def INQ: size = 64;
let inq: [MAXTHREADS * INQ]u8 = [0...];
let inhead: [MAXTHREADS]size = [0...];
let intail: [MAXTHREADS]size = [0...];
let incount: [MAXTHREADS]size = [0...];

// The thread a session is showing: the one most recently started in it and still
// running. A shell and the program it started share a session, and the program
// is the one that must read the keyboard, exactly as a terminal hands input to
// the foreground job rather than to the shell behind it. NONE means the session
// has no job of its own, and the shell behind it takes the input.
def MAXSES: size = session::MAXSESSIONS;
let ses_fg: [MAXSES]size = [MAXSES...];

// The shell behind each session. A session's foreground job may come and go, and
// when it does the keystrokes have to go back to the shell that owns the
// session rather than to whichever thread happens to come first: the kernel's
// own first process is a monitor that never reads the keyboard, and it is the
// first live thread in the session the boot shell runs in.
let ses_shell: [MAXSES]size = [MAXSES...];

// The threads that draw into a session of their own. Once such a thread has
// asked for a drawing session its writes to /dev/fb never fall back to the
// screen: if the session is gone the writes land nowhere, rather than a
// program that lost its session taking the display over behind the desktop's
// back.
let gfxof: [MAXTHREADS]bool = [false...];

// Threads blocked in a session wait. A doorbell wakes them, and a deadline
// wakes them without a bell. Waiting is a real scheduler state: a program that
// waits gives its slice away rather than spinning on the clock.
let waiting: [MAXTHREADS]bool = [false...];
let waitses: [MAXTHREADS]size = [0...];
let waitexp: [MAXTHREADS]u64 = [0...];
let waituntil: [MAXTHREADS]u64 = [0...];

// Remembers that a thread now draws into a session of its own.
export fn set_gfx(id: size, v: bool) void = {
	if (id < MAXTHREADS) {
		gfxof[id] = v;
	};
};

// Whether a thread is one that draws into a session rather than at the screen.
export fn is_gfx(id: size) bool = {
	return id < MAXTHREADS && gfxof[id];
};

// The session the next thread started belongs to. MAXSES means "the session of
// whoever is starting it", which is right for a program a shell runs.
let spawn_ses: size = MAXSES;

// Names the session a process about to be started should belong to.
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

// Records which shell owns a session, so a session with nothing running in it
// still has somewhere to put keystrokes.
export fn bind_shell(id: size, wi: size) void = {
	if (wi < MAXSES && id != NOID && id < MAXTHREADS) {
		ses_shell[wi] = id;
	};
};

fn push_input(t: size, b: u8) void = {
	if (t >= MAXTHREADS || incount[t] == INQ) {
		return;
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

// The thread the keyboard belongs to right now. The keyboard records this
// when a key arrives, so a program that only reads key edges cannot leave its
// typing behind for whoever gets the keyboard next.
export fn focus_thread() size = return input_thread();

// Files a byte against the thread that owned the keyboard when its key came
// in. The byte may be made later, when a reader turns a scancode into a letter.
export fn queue_input_to(t: size, b: u8) void = {
	if (b != 0) {
		push_input(t, b);
	};
};

// Returns the next byte addressed to the calling thread. Input was filed when
// it arrived, not now: a program that reads only key edges must not leave its
// typing behind for whatever gets the keyboard next.
export fn deliver(b: u8) u8 = {
	_ = b;
	return pop_input();
};

// Drops anything a thread had not read before its slot was reused.
fn clear_input(t: size) void = {
	inhead[t] = 0;
	intail[t] = 0;
	incount[t] = 0;
};

// Remembers the command a thread was started with, so that ps can say what
// it is doing.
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

// Sends the output of a thread to a file instead of the screen. An empty
// path puts it back on the screen. The offset is where in the file the
// output goes, which is the end of it when the file is being added to.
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

// The file the output of a thread goes to. The name is empty when the output
// goes to the screen.
export fn redirect_path(id: size) str = {
	if (id >= MAXTHREADS) {
		return "";
	};
	if (threads[id].redirlen == 0) {
		return "";
	};
	return *(&threads[id].redir[..threads[id].redirlen]: *str);
};

// Where in that file the next piece of output goes.
export fn redirect_place(id: size) u64 = {
	if (id >= MAXTHREADS) {
		return 0;
	};
	return threads[id].rediroff;
};

// Moves the place in the file that the output of a thread goes to.
export fn redirect_advance(id: size, n: u64) void = {
	if (id < MAXTHREADS) {
		threads[id].rediroff += n;
	};
};

// The thread that is running at the moment.
export fn current_id() size = {
	return current;
};

// The processes that are running, one per line: the number of the process
// and the command it was started with.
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

// Stops a process. The one doing the killing is left to stop on its own:
// what it is standing in cannot be taken away while it is in it.
export fn kill(id: size) bool = {
	if (id >= nthreads || !threads[id].alive) {
		return false;
	};
	threads[id].alive = false;
	cleanup(id);
	return true;
};

// A number written into a buffer, in decimal.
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
	const wi = threads[current].ses;
	threads[current].alive = false;
	if (wi < MAXSES && ses_fg[wi] == current) {
		ses_fg[wi] = MAXSES;
	};
	cleanup(current);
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

fn enter(id: size, stack: uintptr, fp: uintptr, space: uintptr) void = {
	// A thread that has never run has no registers worth keeping, so it gets
	// a cleared area rather than whatever the last user of the slot left.
	clear_input(id);
	waiting[id] = false;
	waitses[id] = 0;
	waitexp[id] = 0;
	waituntil[id] = 0;
	const save = thread_fpu(id);
	for (let i = 0z; i < FPU_SZ; i += 1) {
		*((save + (i: uintptr)): *u8) = 0;
	};
	architecture::fpu_init(save);
	// A thread started on behalf of a particular terminal belongs to that
	// terminal, not to the session of whichever process happened to ask for
	// it. Setting this before starting the process matters: the very first
	// thing a new shell prints is its banner, and it must not land in the
	// session it was opened over.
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

// Hands out user memory for the running process, mapping fresh frames into its
// session and returning the user virtual address.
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

// Maps a shared surface into the running process. The frames are pinned by
// gfx, so a process leaving does not put them back in the allocator while the
// compositor is still drawing from them.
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

// Writes a wait result into the saved register frame of a thread that is not
// running, so it sees the answer as soon as it is scheduled again.
fn finish_wait(id: size, result: u64) void = {
	if (id >= MAXTHREADS || !waiting[id]) {
		return;
	};
	waiting[id] = false;
	waituntil[id] = 0;
	if (threads[id].frame != 0) {
		const r = (threads[id].frame): *architecture::registers;
		r.rax = result;
	};
};

fn wake_expired() void = {
	const now = architecture::millis();
	for (let i = 0z; i < nthreads; i += 1) {
		if (waiting[i] && waituntil[i] != 0 && now >= waituntil[i]) {
			finish_wait(i, ~0u64);
		};
	};
};

// Parks the running thread on a session until its bell changes. A timeout of
// zero waits forever; otherwise the clock wakes it even with no bell.
export fn wait_start(ses: size, expected: u64, timeout: u64) void = {
	const id = current;
	waiting[id] = true;
	waitses[id] = ses;
	waitexp[id] = expected;
	waituntil[id] = if (timeout == 0) 0 else architecture::millis() + timeout;
};

// Rings a session's doorbell for every thread waiting on it. The result each
// one sees is the generation the record reached, so a caller can tell whether
// it slept through more than one bell.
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
	// Park the outgoing thread's FPU and SSE registers before touching the
	// incoming one's, so the two never share an area.
	if (fpuready[current]) {
		architecture::fpu_save(threads[current].fpu);
	};
	let next = current;
	for (let i = 1z; i <= nthreads; i += 1) {
		const j = (current + i) % nthreads;
		if (threads[j].alive && !waiting[j]) {
			next = j;
			break;
		};
	};
	current = next;
	// If nobody else can run, a waiter has to be let go rather than left
	// asleep with no thread left to ring its bell.
	if (waiting[current]) {
		finish_wait(current, ~0u64);
	};
	// Output follows the running thread into its own session.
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

// Terminates the running thread after a fault and returns the next frame.
export fn fault_kill() uintptr = {
	threads[current].alive = false;
	cleanup(current);
	return pick_next();
};
