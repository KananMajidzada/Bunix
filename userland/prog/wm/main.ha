use fb;
use rt;
use wmkit;

// WM user program. Kernel gives bytes/frames through /dev files.

type mouseev = struct @packed {
	dx: i16,
	dy: i16,
	btn: u8,
	pad: [5]u8,
};

type raw = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

let rawbuf = raw { data = 0, length = 0, capacity = 0 };
fn bytes(p: uintptr, n: size) []u8 = {
	rawbuf.data = p;
	rawbuf.length = n;
	rawbuf.capacity = n;
	return *(&rawbuf: *[]u8);
};

fn put64(b: []u8, at: size, v: u64) void = {
	for (let i = 0z; i < 8; i += 1) {
		b[at + i] = (v >> ((i * 8): u64)): u8;
	};
};

fn get64(b: []u8, at: size) u64 = {
	let v = 0u64;
	for (let i = 0z; i < 8; i += 1) {
		v |= (b[at + i]: u64) << ((i * 8): u64);
	};
	return v;
};

fn has_flag(flag: str) bool = {
	const a = rt::arg();
	const b = *(&a: *[]u8);
	const f = *(&flag: *[]u8);
	if (len(b) < len(f)) {
		return false;
	};
	for (let i = 0z; i + len(f) <= len(b); i += 1) {
		let j = 0z;
		for (j < len(f) && b[i + j] == f[j]) {
			j += 1;
		};
		if (j == len(f)) {
			return true;
		};
	};
	return false;
};

fn terminal() bool = {
	let did = false;
	for (let pass = 0z; pass < 16; pass += 1) {
		let b: [512]u8 = [0...];
		const n = rt::readfile("/dev/sessionout", b[..]);
		if (n == 0) {
			break;
		};
		did = true;
		let i = 0z;
		for (i + 1 < n) {
			wmkit::feed(b[i]: size, b[i + 1]);
			i += 2;
		};
	};
	return did;
};

fn requests() bool = {
	let b: [64]u8 = [0...];
	const n = rt::readfile("/dev/gfxreq", b[..]);
	if (n < 3) {
		return false;
	};
	const name = b[1..1 + (b[0]: size)];
	const id = b[1 + (b[0]: size)]: size;
	const from = b[2 + (b[0]: size)]: size;
	const wi = wmkit::claim_gfx(name, id, from);
	wmkit::set_out_win(wi);
	let w = 0z;
	let h = 0z;
	wmkit::gfx_dims(wi, &w, &h);
	// Kernel no-session is ~0; kit wmkit::NONE is a small slot marker.
	const answer = if (wi == wmkit::NONE) ~0z else wi;
	let reply: [32]u8 = [0...];
	put64(reply[..], 0, answer: u64);
	put64(reply[..], 8, w: u64);
	put64(reply[..], 16, h: u64);
	put64(reply[..], 24, wmkit::gfx_surface(wi): u64);
	_ = rt::writefile("/dev/gfxreply", reply[..]);
	return true;
};

fn frames() bool = {
	let hdr: [32]u8 = [0...];
	const n = rt::readat("/dev/gfxframe", 0, hdr[..]);
	if (n < 32) {
		return false;
	};
	const wi = get64(hdr[..], 0): size;
	const off = get64(hdr[..], 8);
	const count = get64(hdr[..], 16): size;
	const room = wmkit::frame_room(wi, off);
	const n = if (count < room) count else room;
	if (n == 0) {
		return false;
	};
	_ = rt::readat("/dev/gfxframe", 32, bytes(wmkit::frame_at(wi, off), n));
	wmkit::frame_ready(wi);
	return true;
};

fn flips() bool = {
	let hdr: [24]u8 = [0...];
	if (rt::readfile("/dev/flip", hdr[..]) != 24) {
		return false;
	};
	return wmkit::surface_show(get64(hdr[..], 0): size,
		get64(hdr[..], 8): size, get64(hdr[..], 16): size);
};

fn exits() bool = {
	let b: [32]u8 = [0...];
	const n = rt::readfile("/dev/sessionexit", b[..]);
	let i = 0z;
	for (i + 1 < n) {
		wmkit::release_owner(b[i]: size, b[i + 1]: size);
		i += 2;
	};
	return i > 0;
};

fn on_new_window(wi: size) size = {
	const s: [1]u8 = [wi: u8];
	_ = rt::writefile("/dev/sessionspawn", s[..]);
	const id = rt::spawn_shared("/sh");
	if (id == ~0u64) {
		return wmkit::NONE;
	};
	const b: [2]u8 = [id: u8, wi: u8];
	_ = rt::writefile("/dev/sessionbind", b[..]);
	return id: size;
};

let lastw: [wmkit::MAXWIN]size = [0...];
let lasth: [wmkit::MAXWIN]size = [0...];
let lastrows: [wmkit::MAXWIN]size = [0...];
let lastcols: [wmkit::MAXWIN]size = [0...];
let lastfocus: size = ~0z;

fn report_state() void = {
	if (wmkit::take_fresh()) {
		const one: [1]u8 = [0];
		_ = rt::writefile("/dev/sessionfresh", one[..]);
	};
	for (let i = 0z; i < wmkit::MAXWIN; i += 1) {
		let w = 0z;
		let h = 0z;
		wmkit::gfx_dims(i, &w, &h);
		if (w != lastw[i] || h != lasth[i]) {
			lastw[i] = w;
			lasth[i] = h;
			let d: [24]u8 = [0...];
			put64(d[..], 0, i: u64);
			put64(d[..], 8, w: u64);
			put64(d[..], 16, h: u64);
			_ = rt::writefile("/dev/gfxdims", d[..]);
		};
	};
	for (let i = 0z; i < wmkit::MAXWIN; i += 1) {
		let rows = 0z;
		let cols = 0z;
		wmkit::text_size(i, &rows, &cols);
		const d: [3]u8 = [i: u8, rows: u8, cols: u8];
		if (rows != lastrows[i] || cols != lastcols[i]) {
			lastrows[i] = rows;
			lastcols[i] = cols;
			_ = rt::writefile("/dev/sessionsize", d[..]);
		};
	};
	const wi = wmkit::focus_win();
	if (wi != lastfocus) {
		lastfocus = wi;
		const one: [1]u8 = [wi: u8];
		_ = rt::writefile("/dev/sessionfocus", one[..]);
	};
};

fn send_event(word: u64) void = {
	let d: [16]u8 = [0...];
	put64(d[..], 0, wmkit::focus_win(): u64);
	put64(d[..], 8, word);
	_ = rt::writefile("/dev/winmouse", d[..]);
};

fn send_pointer(btn: u8) void = {
	let x = 0z;
	let y = 0z;
	wmkit::gfx_pointer(&x, &y);
	send_event(x: u64 | y: u64 << 16 | btn: u64 << 32);
};

fn grabbed() bool = {
	let ses: [1]u8 = [0];
	return rt::readfile("/dev/wingrab", ses[..]) == 1
		&& ses[0]: size == wmkit::focus_win()
		&& wmkit::is_graphic(ses[0]);
};

fn arg_is(word: str) bool = {
	const a = rt::arg();
	const b = *(&a: *[]u8);
	const w = *(&word: *[]u8);
	let i = 0z;
	for (i < len(b)) {
		for (i < len(b) && b[i] == (' ': u8)) {
			i += 1;
		};
		let j = i;
		for (j < len(b) && b[j] != (' ': u8)) {
			j += 1;
		};
		if (j > i && j - i == len(w)) {
			let k = 0z;
			for (k < len(w) && b[i + k] == w[k]) {
				k += 1;
			};
			if (k == len(w)) {
				return true;
			};
		};
		i = j;
	};
	return false;
};

export @symbol("main") fn main() void = {
	if (arg_is("bao")) {
		rt::println("wm: starting bao");
		const pid = rt::spawn_shared("/bin/bao");
		if (pid != ~0u64) {
			for (rt::alive(pid)) {
				rt::cop();
			};
		};
		return;
	};
	const init = has_flag("--init");
	if (!init) {
		rt::println("wm: starting terminal shell");
	};
	fb::init();
	if (!fb::active()) {
		rt::println("wm: no framebuffer");
		return;
	};
	wmkit::load();
	wmkit::new_win_hook = &on_new_window;
	wmkit::exit_hook = &rt::exit;
	wmkit::begin(init);
	let ev: [8]u8 = [0...];
	for (true) {
		let work = terminal();
		if (requests()) {
			work = true;
		};
		if (frames()) {
			work = true;
		};
		if (flips()) {
			work = true;
		};
		if (exits()) {
			work = true;
		};
		const held = grabbed();
		wmkit::hide_pointer(held);
		for (let pass = 0z; pass < 4; pass += 1) {
			const n = rt::readfile("/dev/mouse", ev[..]);
			if (n != 8) {
				break;
			};
			const e = *(&ev: *mouseev);
			if (held) {
				send_event((e.dx: u64 & 0xFFFF)
					| (e.dy: u64 & 0xFFFF) << 16
					| e.btn: u64 << 32 | 1u64 << 40);
			} else if (wmkit::mouse(e.dx: int, e.dy: int, e.btn).app) {
				send_pointer(e.btn);
			};
			work = true;
		};
		wmkit::poll();
		report_state();
		wmkit::flush();
		rt::cop();
	};
};
