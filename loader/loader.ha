use architecture;
use console;
use config_build;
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

export fn run(arg: str) size = run_with(arg, false, false);

export fn run_fresh(arg: str) size = run_with(arg, true, false);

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
	tuxbun: bool,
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
		tuxbun,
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
	main_entry: u64,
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
	// RANDOM EXECFN NULL. (No envp - minimal ld.so expects auxv right after argv)
	const naux = 13u64;
	// SysV ABI stack: argc, argv[0], NULL, envp NULL, then auxv pairs.
	const vecbytes = (4 + naux * 2 + 1) * 8;
	let vec = (cur - vecbytes) & ~15u64;
	stk_u64(topframe, vec, 1);              // argc = 1
	stk_u64(topframe, vec + 8, execva);     // argv[0] = path
	stk_u64(topframe, vec + 16, 0);         // argv[1] = NULL
	stk_u64(topframe, vec + 24, 0);         // envp[0] = NULL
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
		case 5 => { key = 9; val = main_entry; };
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
	const e: uintptr = (entry: uintptr);
	const u: uintptr = (vec: uintptr);
	const h: uintptr = (image_end: uintptr);
	const he: uintptr = (HEAP_END: uintptr);
	const id = sched::spawn_user(e, u, 0, 0, space, h, he, true);
	if (id != sched::NOID) {
		if (config_build::tuxbun_enabled) {
			sched::set_tuxbun(id);
		};
		fs::ns_install(id, false);
		sched::set_cmd(id, path);
	};
	return id;
};

// Map an ELF file into a new address space.
// Returns (space, entry, hi, phdr_va) or (0,0,0,0) on failure.
fn map_elf_file(
	path: str,
	space: *uintptr,
	entry: *u64,
	hi: *u64,
	phdr_va: *u64,
	has_entry: *bool,
) size = {
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&path: *str), &st) || st.isdir || st.length < 64) {
		console::print("DBG: stat failed\n");
		return 0;
	};
	const pages = roundup(st.length) / PAGE;
	const bytes = mem::frames_alloc(pages);
	if (bytes == 0) {
		console::print("DBG: frames_alloc failed\n");
		return 0;
	};
	const got = fs::read(*(&path: *str), slice_of(bytes, st.length: size));
	if (got < 64) {
		console::print("DBG: read too short\n");
		mem::release(bytes);
		return 0;
	};
	if (*((bytes + 4: uintptr): *u8) != ELFCLASS64) {
		console::print("DBG: not ELF64\n");
		mem::release(bytes);
		return 0;
	};
	const etype = *((bytes + 16: uintptr): *u16);
	if (etype != ETEXEC && etype != ETDYN) {
		console::print("DBG: wrong ELF type\n");
		mem::release(bytes);
		return 0;
	};
	const ent = *((bytes + 24: uintptr): *u64);
	const phoff = *((bytes + 32: uintptr): *u64);
	const phnum = *((bytes + 56: uintptr): *u16);
	const phent = *((bytes + 54: uintptr): *u16);
	if (phent: u64 < PHENT || phnum == 0 || phnum > MAXPH) {
		console::print("DBG: bad phdrs\n");
		mem::release(bytes);
		return 0;
	};
	if (phoff + phnum: u64 * phent: u64 > st.length) {
		console::print("DBG: phdrs beyond file\n");
		mem::release(bytes);
		return 0;
	};

	let lo = ~0u64;
	let h = 0u64;
	let pdr = 0u64;
	for (let i = 0u16; i < phnum; i += 1) {
		const ph = bytes + (phoff + (i: u64) * phent: u64): uintptr;
		const ptype = *((ph): *u32);
		if (ptype == 6) {
			pdr = *((ph + 16: uintptr): *u64);
			continue;
		};
		if (ptype != PTLOAD) {
			continue;
		};
		if (pdr == 0) {
			pdr = *((ph + 16: uintptr): *u64)
				- *((ph + 8: uintptr): *u64) + phoff;
		};
		const start = *((ph + 16: uintptr): *u64) & ~(PAGE - 1);
		const end = roundup(*((ph + 16: uintptr): *u64) + *((ph + 40: uintptr): *u64));
		if (start < lo) {
			lo = start;
		};
		if (end > h) {
			h = end;
		};
	};
	if (lo >= h || lo < BASE || h >= HEAP_END) {
		console::print("DBG: vaddr validation failed\n");
		mem::release(bytes);
		return 0;
	};

	const span = h - lo;
	const frames = mem::frames_alloc(span / PAGE);
	if (frames == 0) {
		mem::release(bytes);
		return 0;
	};
	const sp = paging::space_new();
	if (sp == 0) {
		mem::release(frames);
		mem::release(bytes);
		return 0;
	};
	for (let i = 0u64; i < span / PAGE; i += 1) {
		paging::map_user(sp, lo + i * PAGE, frames + (i * PAGE): uintptr, true);
	};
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
		if (vaddr < lo || vaddr > h) {
			continue;
		};
		const dst = frames + (vaddr - lo): uintptr;
		const room = h - vaddr;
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
	*has_entry = has_entry_section(bytes, st.length);
	mem::release(bytes);
	*space = sp;
	*entry = ent;
	*hi = h;
	*phdr_va = pdr;
	return 1;
};
// Flat x86-64 image linked at BASE, mapped from its program headers.
fn run_elf(path: []u8, payload: []u8) size = {
	let st = fs::filestat { length = 0, isdir = false, mtime = 0, mode = 0 };
	if (!fs::stat(*(&path: *str), &st) || st.isdir || st.length < 64) {
		return sched::NOID;
	};
	const hdr_pages = roundup(st.length) / PAGE;
	const hdr_bytes = mem::frames_alloc(hdr_pages);
	if (hdr_bytes == 0) {
		return sched::NOID;
	};
	const got = fs::read(*(&path: *str), slice_of(hdr_bytes, st.length: size));
	if (got < 64) {
		mem::release(hdr_bytes);
		return sched::NOID;
	};
	if (*((hdr_bytes + 4: uintptr): *u8) != ELFCLASS64) {
		mem::release(hdr_bytes);
		return sched::NOID;
	};
	const etype = *((hdr_bytes + 16: uintptr): *u16);
	if (etype != ETEXEC && etype != ETDYN) {
		mem::release(hdr_bytes);
		return sched::NOID;
	};
	const m_entry = *((hdr_bytes + 24: uintptr): *u64);
	const m_phoff = *((hdr_bytes + 32: uintptr): *u64);
	const m_phnum = *((hdr_bytes + 56: uintptr): *u16);
	const m_phent = *((hdr_bytes + 54: uintptr): *u16);
	if (m_phent: u64 < PHENT || m_phnum == 0 || m_phnum > MAXPH) {
		mem::release(hdr_bytes);
		return sched::NOID;
	};
	if (m_phoff + m_phnum: u64 * m_phent: u64 > st.length) {
		mem::release(hdr_bytes);
		return sched::NOID;
	};

	let interp = false;
	let interp_path: [256]u8 = [0...];
	let interp_len: size = 0;
	let m_phdr_va = 0u64;
	for (let i = 0u16; i < m_phnum; i += 1) {
		const ph = hdr_bytes + (m_phoff + (i: u64) * m_phent: u64): uintptr;
		const ptype = *((ph): *u32);
		if (ptype == 3) {
			interp = true;
			const poff = *((ph + 8: uintptr): *u64);
			const filesz = *((ph + 32: uintptr): *u64);
			if (poff + filesz <= st.length && filesz < 255) {
				let n = filesz: size;
				if (n > 0 && *((hdr_bytes + (poff + (n - 1): u64): uintptr): *u8) == 0) {
					n -= 1;
				};
				for (let j = 0z; j < n; j += 1) {
					interp_path[j] = *((hdr_bytes + (poff + j: u64): uintptr): *u8);
				};
				interp_len = n;
				interp_path[interp_len] = 0;
			};
			continue;
		};
		if (ptype == 6) {
			m_phdr_va = *((ph + 16: uintptr): *u64);
			continue;
		};
		if (ptype != PTLOAD) {
			continue;
		};
		if (m_phdr_va == 0) {
			m_phdr_va = *((ph + 16: uintptr): *u64)
				- *((ph + 8: uintptr): *u64) + m_phoff;
		};
	};
	mem::release(hdr_bytes);

	if (interp) {
		// Dynamic ELF: load interpreter, pass main program info to finish_tuxbun.
		const interp_str = interp_path[..interp_len];
		let isp: uintptr = 0;
		let ientry: u64 = 0;
		let ihi: u64 = 0;
		let iphdr: u64 = 0;
		let _he: bool = false;
		if (map_elf_file(*(&interp_str: *str), &isp, &ientry, &ihi, &iphdr, &_he) == 0) {
			return sched::NOID;
		};
		if (isp == 0) {
			return sched::NOID;
		};
		// For dynamic ELFs, main program is loaded by ld.so at runtime.
		// Don't validate main program's virtual addresses against BASE/HEAP_END.
		return finish_tuxbun(isp, ientry, m_entry, ihi, path, m_phdr_va);
	};

	let isp: uintptr = 0;
	let ientry: u64 = 0;
	let ihi: u64 = 0;
	let iphdr: u64 = 0;
	let he: bool = false;
	if (map_elf_file(*(&path: *str), &isp, &ientry, &ihi, &iphdr, &he) == 0) {
		return sched::NOID;
	};
	if (isp == 0) {
		return sched::NOID;
	};
		if (he) {
			return finish(isp, ientry, ihi, payload, false, true, path);
		};
	return finish_tuxbun(isp, ientry, ientry, ihi, path, iphdr);
};


export fn run_with(arg: str, fresh: bool, tuxbun: bool) size = {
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

	return finish(space, entry, BASE + image_bytes, payload, fresh, tuxbun, b);
};
