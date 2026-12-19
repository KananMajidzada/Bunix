use fb;
use rt;
use wmkit;

// bao: tiling window manager. Kernel gives bytes/frames through /dev files.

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
	// A short read must not slice past what came back.
	const nlen = b[0]: size;
	if (n < 3 + nlen) {
		return false;
	};
	const name = b[1..1 + nlen];
	const id = b[1 + nlen]: size;
	const from = b[2 + nlen]: size;
	const wi = wmkit::claim_gfx(name, id, from);
	wmkit::set_out_win(wi);
	let w = 0z;
	let h = 0z;
	wmkit::gfx_dims(&w, &h);
	// Kernel no-session is ~0; kit wmkit::NONE is a small slot marker.
	const answer = if (wi == wmkit::NONE) ~0z else wi;
	let reply: [32]u8 = [0...];
	put64(reply[..], 0, answer: u64);
	put64(reply[..], 8, w: u64);
	put64(reply[..], 16, h: u64);
	put64(reply[..], 24, wmkit::gfx_surface(): u64);
	_ = rt::writefile("/dev/gfxreply", reply[..]);
	return true;
};

let lastframe = 0u64;
let lastflip = 0u64;

def MAXFRAME: size = 1280 * 1024 * 4;
let frame_scratch: uintptr = 0;

fn frames() bool = {
	let hdr: [32]u8 = [0...];
	const n = rt::readat("/dev/gfxframe", 0, hdr[..]);
	if (n < 32) {
		return false;
	};
	const seq = get64(hdr[..], 24);
	if (seq == lastframe) {
		return false;
	};
	lastframe = seq;
	const wi = get64(hdr[..], 0): size;
	const off = get64(hdr[..], 8);
	const count = get64(hdr[..], 16): size;
	if (wi == wmkit::NONE || count == 0 || count > MAXFRAME) {
		return false;
	};
	if (frame_scratch == 0) {
		frame_scratch = rt::page_alloc(1282);
		if (frame_scratch == 0) {
			return false;
		};
	};
	const got = rt::readat("/dev/gfxframe", 32,
		bytes(frame_scratch, count));
	if (got > 0) {
		wmkit::draw_frame(wi, bytes(frame_scratch, got), off);
	};
	return true;
};

fn flips() bool = {
	let hdr: [16]u8 = [0...];
	const n = rt::readfile("/dev/flip", hdr[..]);
	if (n < 16) {
		return false;
	};
	const seq = get64(hdr[..], 8);
	if (seq == lastflip) {
		return false;
	};
	lastflip = seq;
	return wmkit::surface_show(get64(hdr[..], 0): size);
};

fn exits() bool = {
	let b: [32]u8 = [0...];
	const n = rt::readfile("/dev/sessionexit", b[..]);
	let i = 0z;
	for (i + 1 < n) {
		wmkit::release_owner(b[i]: size);
		i += 2;
	};
	return i > 0;
};

fn on_new_window(wi: size) void = {
	const s: [1]u8 = [wi: u8];
	_ = rt::writefile("/dev/sessionspawn", s[..]);
	const id = rt::spawn_shared("/sh");
	if (id == ~0u64) {
		return;
	};
	const b: [2]u8 = [id: u8, wi: u8];
	_ = rt::writefile("/dev/sessionbind", b[..]);
};

fn on_close_window(wi: size) void = {
	const s: [1]u8 = [wi: u8];
	_ = rt::writefile("/dev/sessiondespawn", s[..]);
};

// Mods tracked from kbd events: bit 0=shift, 1=ctrl, 2=alt, 3=ext
// Mods tracked from kbd events: bit 0=shift, 1=ctrl, 2=alt, 3=ext
let kbd_mods: u8 = 0;

fn kbd_event(ch: u8, mods: u8) bool = {
	if ((mods & 4) == 0) {
		return false;
	};
	// With no window left this is the only way back.
	if (ch == 110) {
		wmkit::new_window(fb::width() / 2, fb::height() / 2);
		return true;
	};
	const f = wmkit::focus_win();
	if (f == wmkit::NONE || f >= wmkit::MAXWIN) {
		return false;
	};
	if (ch == 104) {
		if (wmkit::nz_count() > 1) {
			let pos = 0z;
			for (pos < wmkit::nz_count()) {
				if (wmkit::zlist_at(pos) == f) { break; };
				pos += 1;
			};
			if (pos + 1 < wmkit::nz_count()) {
				wmkit::set_focus(wmkit::zlist_at(pos + 1));
				wmkit::retile();
			};
		};
		return true;
	};
	if (ch == 108) {
		if (wmkit::nz_count() > 1) {
			let pos = 0z;
			for (pos < wmkit::nz_count()) {
				if (wmkit::zlist_at(pos) == f) { break; };
				pos += 1;
			};
			if (pos > 0) {
				wmkit::set_focus(wmkit::zlist_at(pos - 1));
				wmkit::retile();
			};
		};
		return true;
	};
	if (ch == 106) {
		if (wmkit::nz_count() > 2) {
			for (let i = 1z; i < wmkit::nz_count(); i += 1) {
				if (wmkit::zlist_at(i) == f) {
					let next = if (i + 1 < wmkit::nz_count()) i + 1 else 1z;
					wmkit::set_focus(wmkit::zlist_at(next));
					wmkit::retile();
					break;
				};
			};
		};
		return true;
	};
	if (ch == 107) {
		if (wmkit::nz_count() > 2) {
			for (let i = 1z; i < wmkit::nz_count(); i += 1) {
				if (wmkit::zlist_at(i) == f) {
					let prev = if (i > 1) i - 1 else wmkit::nz_count() - 1z;
					wmkit::set_focus(wmkit::zlist_at(prev));
					wmkit::retile();
					break;
				};
			};
		};
		return true;
	};
	if (ch == 99) {
		wmkit::close_window(f);
		return true;
	};
	if (ch == 109) {
		if (wmkit::nz_count() > 1) {
			let pos = 0z;
			for (pos < wmkit::nz_count()) {
				if (wmkit::zlist_at(pos) == f) { break; };
				pos += 1;
			};
			if (pos != 0) {
				wmkit::swap_zlist(0, pos);
				wmkit::set_focus(wmkit::zlist_at(0));
				wmkit::retile();
			};
		};
		return true;
	};
	return false;
};


fn keyboard() bool = {
	let b: [128]u8 = [0...];
	const n = rt::readfile("/dev/kbd", b[..]);
	if (n < 8) {
		return false;
	};
	let i = 0z;
	let work = false;
	for (i + 8 <= n) {
		const e = get64(b[..], i);
		i += 8;
		const sc = e & 0xFF;
		const up = (e & 0x100) != 0;
		
		if (sc == 0x2A || sc == 0x36) { if (!up) { kbd_mods |= 1; } else { kbd_mods &= ~1; }; continue; };
		if (sc == 0x1D) { if (!up) { kbd_mods |= 2; } else { kbd_mods &= ~2; }; continue; };
		if (sc == 0x38) { if (!up) { kbd_mods |= 4; } else { kbd_mods &= ~4; }; continue; };
		if (sc == 0xE0) { kbd_mods |= 8; continue; };
		if (sc == 0x9D) { kbd_mods &= ~2; continue; };
		if (sc == 0xB8) { kbd_mods &= ~4; continue; };
		if (up) { continue; };
		
		const shifted = (kbd_mods & 1) != 0;
		// Indexed by set 1 scancode ('q' is 0x10, 'a' is 0x1E).
		const unshifted_map: [58]u8 = [0, 0, '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '-', '=', 0, 0, 'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p', '[', ']', 0, 0, 'a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', ';', '\'', '`', 0, '\\', 'z', 'x', 'c', 'v', 'b', 'n', 'm', ',', '.', '/', 0, '*', 0, ' '];
		const shifted_map: [58]u8 = [0, 0, '!', '@', '#', '$', '%', '^', '&', '*', '(', ')', '_', '+', 0, 0, 'Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P', '{', '}', 0, 0, 'A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L', ':', '"', '~', 0, '|', 'Z', 'X', 'C', 'V', 'B', 'N', 'M', '<', '>', '?', 0, '*', 0, ' '];
		let ch: u8 = 0;
		if (sc < 58) {
			if (shifted) { ch = shifted_map[sc]; } else { ch = unshifted_map[sc]; };
		};
		if (ch != 0 && kbd_event(ch, kbd_mods)) {
			work = true;
		};
	};
	return work;
};
let lastw: size = ~0z;
let lasth: size = ~0z;
let lastfocus: size = ~0z;

fn report_state() void = {
	if (wmkit::take_fresh()) {
		const one: [1]u8 = [0];
		_ = rt::writefile("/dev/sessionfresh", one[..]);
	};
	let w = 0z;
	let h = 0z;
	wmkit::gfx_dims(&w, &h);
	if (w != lastw || h != lasth) {
		lastw = w;
		lasth = h;
		let d: [16]u8 = [0...];
		put64(d[..], 0, w: u64);
		put64(d[..], 8, h: u64);
		_ = rt::writefile("/dev/gfxdims", d[..]);
	};
	const wi = wmkit::focus_win();
	if (wi != lastfocus) {
		lastfocus = wi;
		const one: [1]u8 = [wi: u8];
		_ = rt::writefile("/dev/sessionfocus", one[..]);
	};
};

export @symbol("main") fn main() void = {
	const init = has_flag("--init");
	if (!init) {
		rt::println("bao: starting terminal shell");
		const off: [1]u8 = [0];
		_ = rt::writefile("/dev/fbconsole", off[..]);
	};
	fb::init();
	if (!fb::active()) {
		rt::println("bao: no framebuffer");
		return;
	};
	wmkit::set_tiling(true);
	wmkit::load();
	wmkit::new_win_hook = &on_new_window;
	wmkit::close_hook = &on_close_window;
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
		for (let pass = 0z; pass < 4; pass += 1) {
			const n = rt::readfile("/dev/mouse", ev[..]);
			if (n != 8) {
				break;
			};
			const e = *(&ev: *mouseev);
			_ = wmkit::mouse(e.dx: int, e.dy: int, e.btn);
			work = true;
		};
		if (keyboard()) {
			work = true;
		};
		wmkit::poll();
		report_state();
		wmkit::flush();
		wmkit::sync();
		rt::cop();
	};
};
