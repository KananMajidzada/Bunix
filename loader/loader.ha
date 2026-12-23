use architecture;
use fs;
use mem;
use paging;
use sched;
use user;

export const BASE: u64 = 0x400000;
// User window: heap from image end, argument page, stack at the top. The ARG
// page sits below the stack guard.
export const WINDOW: u64 = 0x2000000;
export const STACK_TOP: u64 = 0x2400000;
export const ARG: u64 = 0x23E0000;
export const HEAP_END: u64 = 0x23E0000;

def PAGE: u64 = 4096;
// Compilers recurse deeply over syntax trees.
def STACK_PAGES: u64 = 16;
def MAXARG: size = 4096;

type hdr = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

fn roundup(n: u64) u64 = (n + PAGE - 1) & ~(PAGE - 1);

fn slice_of(addr: uintptr, n: size) []u8 = {
	const h = hdr { data = addr, length = n, capacity = n };
	return *(&h: *[]u8);
};

export fn reserve() void = {
	mem::reserve(BASE: uintptr, WINDOW);
};

export fn run(arg: str) size = run_with(arg, false);

export fn run_fresh(arg: str) size = run_with(arg, true);

// Program names match by last path element.
fn pick(b: []u8) int = {
	let e = 0z;
	for (e < len(b) && b[e] != (' ': u8)) {
		e += 1;
	};
	let s = 0z;
	for (let i = 0z; i < e; i += 1) {
		if (b[i] == ('/': u8)) {
			s = i + 1;
		};
	};
	const word = b[s..e];
	for (let i = 0z; i < len(user::programs); i += 1) {
		const nm = *(&user::programs[i].nam: *[]u8);
		if (same(nm, word)) {
			return i: int;
		};
	};
	return -1;
};

fn same(a: []u8, b: []u8) bool = {
	if (len(a) != len(b)) {
		return false;
	};
	for (let i = 0z; i < len(a); i += 1) {
		if (a[i] != b[i]) {
			return false;
		};
	};
	return true;
};

fn rest_of(b: []u8) []u8 = {
	let e = 0z;
	for (e < len(b) && b[e] != (' ': u8)) {
		e += 1;
	};
	if (e < len(b)) {
		e += 1;
	};
	return b[e..];
};

fn first_word(b: []u8) []u8 = {
	let e = 0z;
	for (e < len(b) && b[e] != (' ': u8)) {
		e += 1;
	};
	return b[..e];
};

fn finish(
	space: uintptr,
	entry: u64,
	image_end: u64,
	payload: []u8,
	fresh: bool,
	cmd: []u8,
) size = {
	// Keep a byte for the C runtime's terminator.
	if (len(payload) >= MAXARG) {
		return sched::NOID;
	};
	for (let i = 0u64; i < STACK_PAGES; i += 1) {
		const frame = mem::frames_alloc(1);
		if (frame == 0) {
			return sched::NOID;
		};
		architecture::store64(frame, 0, (PAGE / 8): size);
		paging::map_user(space, STACK_TOP - (i + 1) * PAGE, frame, true);
	};
	const aframe = mem::frames_alloc(1);
	if (aframe == 0) {
		return sched::NOID;
	};
	architecture::store64(aframe, 0, (PAGE / 8): size);
	paging::map_user(space, ARG, aframe, true);
	if (len(payload) > 0) {
		architecture::memcpy(aframe, (&payload[0]: uintptr), len(payload));
	};
	*((aframe + (len(payload): uintptr)): *u8) = 0;
	const id = sched::spawn_user(
		entry: uintptr,
		STACK_TOP: uintptr,
		ARG: uintptr,
		len(payload),
		space,
		image_end: uintptr,
		HEAP_END: uintptr,
	);
	if (id != sched::NOID) {
		fs::ns_install(id, fresh);
		sched::set_cmd(id, cmd);
	};
	return id;
};

def PTLOAD: u32 = 1;
def ELFCLASS64: u8 = 2;
def ETEXEC: u16 = 2;
def EM_X86_64: u16 = 62;
def ETDYN: u16 = 3;
def PHENT: u64 = 56;
def MAXPH: u16 = 64;

fn looks_executable(path: []u8) bool = {
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&path: *str), &st) || st.isdir || st.length < 64) {
		return false;
	};
	let head: [4]u8 = [0...];
	const n = fs::read(*(&path: *str), head[..]);
	return n == 4 && head[0] == 0x7f && head[1] == ('E': u8) &&
		head[2] == ('L': u8) && head[3] == ('F': u8);
};

// Flat x86-64 image linked at BASE, mapped from its program headers.
fn run_elf(path: []u8, payload: []u8) size = {
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&path: *str), &st) || st.isdir || st.length < 64
			|| st.length > WINDOW) {
		return sched::NOID;
	};
	const fpages = roundup(st.length) / PAGE;
	const bytes = mem::frames_alloc(fpages);
	if (bytes == 0) {
		return sched::NOID;
	};
	const got = fs::read(*(&path: *str), slice_of(bytes, st.length: size));
	if (got < 64) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};
	if (*((bytes + 4: uintptr): *u8) != ELFCLASS64) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};
	const etype = *((bytes + 16: uintptr): *u16);
	if ((etype != ETEXEC && etype != ETDYN)
			|| *((bytes + 18: uintptr): *u16) != EM_X86_64) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};
	const entry = *((bytes + 24: uintptr): *u64);
	const phoff = *((bytes + 32: uintptr): *u64);
	const phnum = *((bytes + 56: uintptr): *u16);
	const phent = *((bytes + 54: uintptr): *u16);
	if (phent: u64 < PHENT || phnum == 0 || phnum > MAXPH) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};
	const phtab = (phnum: u64) * (phent: u64);
	if (phoff > st.length || phtab > st.length - phoff) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};

	let lo = ~0u64;
	let hi = 0u64;
	for (let i = 0u16; i < phnum; i += 1) {
		const ph = bytes + (phoff + (i: u64) * phent: u64): uintptr;
		if (*((ph): *u32) != PTLOAD) {
			continue;
		};
		const vaddr = *((ph + 16: uintptr): *u64);
		const filesz = *((ph + 32: uintptr): *u64);
		const memsz = *((ph + 40: uintptr): *u64);
		if (filesz > memsz || memsz > ~0u64 - vaddr
				|| vaddr + memsz > ~0u64 - (PAGE - 1)) {
			mem::release_run(bytes, fpages);
			return sched::NOID;
		};
		const start = vaddr & ~(PAGE - 1);
		const end = roundup(vaddr + memsz);
		if (start < lo) {
			lo = start;
		};
		if (end > hi) {
			hi = end;
		};
	};
	if (lo >= hi || lo < BASE || hi >= HEAP_END || entry < lo || entry >= hi) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};

	const span = hi - lo;
	const spages = span / PAGE;
	const frames = mem::frames_alloc(spages);
	if (frames == 0) {
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};
	const space = paging::space_new();
	if (space == 0) {
		mem::release_run(frames, spages);
		mem::release_run(bytes, fpages);
		return sched::NOID;
	};
	for (let i = 0u64; i < spages; i += 1) {
		paging::map_user(space, lo + i * PAGE, frames + (i * PAGE): uintptr, true);
	};
	// Fresh frames are not zeroed: clear the BSS gap.
	const zero_words = span / 8;
	if (zero_words > 0) {
		architecture::store64(frames, 0, zero_words: size);
	};
	for (let i = zero_words * 8; i < span; i += 1) {
		*((frames + (i: uintptr)): *u8) = 0;
	};
	for (let i = 0u16; i < phnum; i += 1) {
		const ph = bytes + (phoff + (i: u64) * phent: u64): uintptr;
		if (*((ph): *u32) != PTLOAD) {
			continue;
		};
		const poff = *((ph + 8: uintptr): *u64);
		const vaddr = *((ph + 16: uintptr): *u64);
		const filesz = *((ph + 32: uintptr): *u64);
		if (vaddr < lo || vaddr > hi) {
			continue;
		};
		const dst = frames + (vaddr - lo): uintptr;
		const room = hi - vaddr;
		let n = filesz;
		if (n > room) {
			n = room;
		};
		if (poff >= st.length) {
			n = 0;
		} else if (n > st.length - poff) {
			n = st.length - poff;
		};
		if (n > 0) {
			architecture::memcpy(dst, bytes + (poff: uintptr), n: size);
		};
	};
	mem::release_run(bytes, fpages);
	const id = finish(space, entry, hi, payload, false, path);
	if (id == sched::NOID) {
		paging::space_free(space);
	};
	return id;
};

def APPS: str = "/mnt/apps/";
def APPPATH: size = 80;

fn app_path(name: []u8, out: []u8) size = {
	const dir = *(&APPS: *[]u8);
	if (len(name) == 0 || len(dir) + 2 * len(name) + 1 > len(out)) {
		return 0;
	};
	for (let i = 0z; i < len(name); i += 1) {
		if (name[i] == '/') {
			return 0;
		};
	};
	out[..len(dir)] = dir[..];
	const at = len(dir) + len(name);
	out[len(dir)..at] = name[..];
	out[at] = '/';
	out[at + 1..at + 1 + len(name)] = name[..];
	return at + 1 + len(name);
};

fn run_with(arg: str, fresh: bool) size = {
	const b = *(&arg: *[]u8);

	// Check filesystem paths before built-ins: pick() matches the last element.
	const word = first_word(b);
	if (len(word) > 0 && word[0] == ('/': u8) && looks_executable(word)) {
		return run_elf(word, rest_of(b));
	};

	const pi = pick(b);
	if (pi < 0) {
		let path: [APPPATH]u8 = [0...];
		const n = app_path(word, path[..]);
		if (n > 0 && looks_executable(path[..n])) {
			return run_elf(path[..n], rest_of(b));
		};
	};

	let blob = slice_of(&user::prog[0]: uintptr, len(user::prog));
	let image_end = user::image_end;
	let entry = user::entry;
	let payload = b;
	if (pi >= 0) {
		const p = &user::programs[pi];
		const pool = (&user::blobs): uintptr;
		blob = slice_of(pool + p.off, p.bytes);
		image_end = p.end;
		entry = p.entry;
		payload = rest_of(b);
	};
	if (len(payload) >= MAXARG || image_end < BASE
			|| image_end > ~0u64 - (PAGE - 1)) {
		return sched::NOID;
	};
	const aligned_end = roundup(image_end);
	if (aligned_end > HEAP_END || entry < BASE || entry >= aligned_end) {
		return sched::NOID;
	};
	const image_bytes = aligned_end - BASE;
	if ((len(blob): u64) > image_bytes) {
		return sched::NOID;
	};

	const space = paging::space_new();
	if (space == 0) {
		return sched::NOID;
	};

	const image_pages = image_bytes / PAGE;
	const frames = mem::frames_alloc(image_pages);
	if (frames == 0) {
		paging::space_free(space);
		return sched::NOID;
	};
	for (let i = 0u64; i < image_pages; i += 1) {
		paging::map_user(space, BASE + i * PAGE, frames + (i * PAGE): uintptr, true);
	};
	if (len(blob) > 0) {
		architecture::memcpy(frames, (&blob[0]: uintptr), len(blob));
	};
	const tail_words = ((image_bytes: size) - len(blob)) / 8;
	if (tail_words > 0) {
		architecture::store64(frames + (len(blob): uintptr), 0, tail_words);
	};
	for (let i = len(blob) + tail_words * 8; i < image_bytes: size; i += 1) {
		*((frames + (i: uintptr)): *u8) = 0;
	};

	const id = finish(space, entry, aligned_end, payload, fresh, b);
	if (id == sched::NOID) {
		paging::space_free(space);
	};
	return id;
};
