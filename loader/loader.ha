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
		paging::map_user(space, STACK_TOP - (i + 1) * PAGE, frame, true);
	};
	const aframe = mem::frames_alloc(1);
	if (aframe == 0) {
		return sched::NOID;
	};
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

// Bunix programs carry an .entry section (the userland link script);
// its absence marks a foreign ELF. TuxBun runs those as Linux binaries.
fn has_entry_section(bytes: uintptr, total: u64) bool = {
	const shoff = *((bytes + 40: uintptr): *u64);
	const shent = *((bytes + 58: uintptr): *u16): u64;
	const shnum = *((bytes + 60: uintptr): *u16): u64;
	const strndx = *((bytes + 62: uintptr): *u16): u64;
	if (shoff == 0 || shent < 64 || shnum == 0 || strndx >= shnum) {
		return false;
	};
	if (shoff + shnum * shent > total) {
		return false;
	};
	const strsec = bytes + (shoff + strndx * shent): uintptr;
	const stroff = *((strsec + 24: uintptr): *u64);
	if (stroff > total) {
		return false;
	};
	const want = ".entry";
	const wb = *(&want: *[]u8);
	for (let i = 0u64; i < shnum; i += 1) {
		const sec = bytes + (shoff + i * shent): uintptr;
		const nameoff = *((sec: uintptr): *u32): u64;
		if (stroff + nameoff + (len(wb): u64) + 1 > total) {
			continue;
		};
		const at = bytes + (stroff + nameoff): uintptr;
		let same = true;
		for (let k = 0z; k < len(wb); k += 1) {
			if (*((at + (k: uintptr)): *u8) != wb[k]) {
				same = false;
			};
		};
		if (same && *((at + (len(wb): uintptr)): *u8) == 0) {
			return true;
		};
	};
	return false;
};

fn stk_put(top: uintptr, va: u64, data: []u8) void = {
	architecture::memcpy(top + ((va - (STACK_TOP - 4096)): uintptr),
		(&data[0]: uintptr), len(data));
};

fn stk_u64(top: uintptr, va: u64, v: u64) void = {
	*((top + ((va - (STACK_TOP - 4096)): uintptr)): *u64) = v;
};

// A Linux (TuxBun) process starts with the SysV stack: argc, argv, NULL,
// envp NULL, auxv, strings above. RDI/RSI stay zero.
fn finish_tuxbun(
	space: uintptr,
	entry: u64,
	image_end: u64,
	path: []u8,
	phdr: u64,
) size = {
	let topframe: uintptr = 0;
	for (let i = 0u64; i < STACK_PAGES; i += 1) {
		const frame = mem::frames_alloc(1);
		if (frame == 0) {
			return sched::NOID;
		};
		paging::map_user(space, STACK_TOP - (i + 1) * PAGE, frame, true);
		if (i == 0) {
			topframe = frame;
		};
	};
	for (let i = 0z; i < 4096; i += 1) {
		*((topframe + (i: uintptr)): *u8) = 0;
	};
	let cur = STACK_TOP;
	cur -= 16;
	const randva = cur;
	for (let i = 0u64; i < 16; i += 1) {
		*((topframe + ((randva - (STACK_TOP - 4096) + i): uintptr)): *u8)
			= ((i * 37 + 11): u8);
	};
	cur -= (len(path): u64) + 1;
	const execva = cur;
	stk_put(topframe, execva, path);
	stk_u64(topframe, execva + (len(path): u64), 0);
	// auxv pairs: PHDR PHENT PAGESZ HWCAP CLKTCK ENTRY UID EUID GID EGID
	// RANDOM EXECFN NULL.
	const naux = 13u64;
	const vecbytes = (4 + naux * 2 + 1) * 8;
	let vec = (cur - vecbytes) & ~15u64;
	stk_u64(topframe, vec, 1);
	stk_u64(topframe, vec + 8, execva);
	stk_u64(topframe, vec + 16, 0);
	stk_u64(topframe, vec + 24, 0);
	let at = vec + 32;
	for (let i = 0u64; i < naux; i += 1) {
		let key = 0u64;
		let val = 0u64;
		switch (i) {
		case 0 => { key = 3; val = phdr; };
		case 1 => { key = 4; val = 56; };
		case 2 => { key = 5; val = 4096; };
		case 3 => { key = 6; val = 0; };
		case 4 => { key = 7; val = 100; };
		case 5 => { key = 9; val = entry; };
		case 6 => { key = 11; val = 0; };
		case 7 => { key = 12; val = 0; };
		case 8 => { key = 13; val = 0; };
		case 9 => { key = 14; val = 0; };
		case 10 => { key = 25; val = randva; };
		case 11 => { key = 31; val = execva; };
		case 12 => { key = 0; val = 0; };
		case => { key = 0; val = 0; };
		};
		stk_u64(topframe, at, key);
		stk_u64(topframe, at + 8, val);
		at += 16;
	};
	const id = sched::spawn_user(
		entry: uintptr,
		vec: uintptr,
		0,
		0,
		space,
		image_end: uintptr,
		HEAP_END: uintptr,
	);
	if (id != sched::NOID) {
		sched::set_tuxbun(id);
		fs::ns_install(id, false);
		sched::set_cmd(id, path);
	};
	return id;
};

// Flat x86-64 image linked at BASE, mapped from its program headers.
fn run_elf(path: []u8, payload: []u8) size = {
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&path: *str), &st) || st.isdir || st.length < 64) {
		return sched::NOID;
	};
	const bytes = mem::frames_alloc(roundup(st.length) / PAGE);
	if (bytes == 0) {
		return sched::NOID;
	};
	const got = fs::read(*(&path: *str), slice_of(bytes, st.length: size));
	if (got < 64) {
		mem::release(bytes);
		return sched::NOID;
	};
	if (*((bytes + 4: uintptr): *u8) != ELFCLASS64) {
		mem::release(bytes);
		return sched::NOID;
	};
	const etype = *((bytes + 16: uintptr): *u16);
	if (etype != ETEXEC && etype != ETDYN) {
		mem::release(bytes);
		return sched::NOID;
	};
	const entry = *((bytes + 24: uintptr): *u64);
	const phoff = *((bytes + 32: uintptr): *u64);
	const phnum = *((bytes + 56: uintptr): *u16);
	const phent = *((bytes + 54: uintptr): *u16);
	if (phent: u64 < PHENT || phnum == 0 || phnum > MAXPH) {
		mem::release(bytes);
		return sched::NOID;
	};
	if (phoff + phnum: u64 * phent: u64 > st.length) {
		mem::release(bytes);
		return sched::NOID;
	};

	let lo = ~0u64;
	let hi = 0u64;
	let interp = false;
	let interp_path: [256]u8 = [0...];
	let interp_len: size = 0;
	let phdr_va = 0u64;
	for (let i = 0u16; i < phnum; i += 1) {
		const ph = bytes + (phoff + (i: u64) * phent: u64): uintptr;
		const ptype = *((ph): *u32);
		if (ptype == 3) {
			// PT_INTERP: dynamic linker path
			interp = true;
			const poff = *((ph + 8: uintptr): *u64);
			const filesz = *((ph + 32: uintptr): *u64);
			if (poff + filesz <= st.length && filesz < 255) {
				for (let j = 0z; j < filesz: size; j += 1) {
					interp_path[j] = *((bytes + (poff + j: u64): uintptr): *u8);
				};
				interp_len = filesz: size;
				interp_path[interp_len] = 0;
			};
			continue;
		};
		if (ptype == 6) {
			phdr_va = *((ph + 16: uintptr): *u64);
			continue;
		};
		if (ptype != PTLOAD) {
			continue;
		};
		if (phdr_va == 0) {
			phdr_va = *((ph + 16: uintptr): *u64)
				- *((ph + 8: uintptr): *u64) + phoff;
		};
		const start = *((ph + 16: uintptr): *u64) & ~(PAGE - 1);
		const end = roundup(*((ph + 16: uintptr): *u64) + *((ph + 40: uintptr): *u64));
		if (start < lo) {
			lo = start;
		};
		if (end > hi) {
			hi = end;
		};
	};
	if (lo >= hi || lo < BASE || hi >= HEAP_END) {
		mem::release(bytes);
		return sched::NOID;
	};

	const span = hi - lo;
	const frames = mem::frames_alloc(span / PAGE);
	if (frames == 0) {
		mem::release(bytes);
		return sched::NOID;
	};
	const space = paging::space_new();
	if (space == 0) {
		mem::release(frames);
		mem::release(bytes);
		return sched::NOID;
	};
	for (let i = 0u64; i < span / PAGE; i += 1) {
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
		if (poff + n > st.length) {
			n = if (poff < st.length) st.length - poff else 0;
		};
		if (n > 0) {
			architecture::memcpy(dst, bytes + (poff: uintptr), n: size);
		};
	};
	// No .entry section: a Linux binary. Dynamic ones need an interp
	// loader; static ones run now.
	const tuxbun = !has_entry_section(bytes, st.length);
	if (tuxbun && interp) {
		mem::release(bytes);
		// Load the dynamic linker (interpreter) instead
		const interp_str = interp_path[..interp_len];
		return run_elf(interp_str, path);
	};
	mem::release(bytes);
	if (tuxbun) {
		return finish_tuxbun(space, entry, hi, path, phdr_va);
	};
	return finish(space, entry, hi, payload, false, path);
};

export fn run_with(arg: str, fresh: bool) size = {
	const b = *(&arg: *[]u8);

	// Check filesystem paths before built-ins: pick() matches the last element.
	const word = first_word(b);
	if (len(word) > 0 && word[0] == ('/': u8) && looks_executable(word)) {
		return run_elf(word, rest_of(b));
	};

	const pi = pick(b);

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
	if (len(payload) > MAXARG) {
		return sched::NOID;
	};

	const space = paging::space_new();
	if (space == 0) {
		return sched::NOID;
	};

	const image_bytes = roundup(image_end) - BASE;
	const image_pages = image_bytes / PAGE;
	const frames = mem::frames_alloc(image_pages);
	if (frames == 0) {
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

	return finish(space, entry, BASE + image_bytes, payload, fresh, b);
};
