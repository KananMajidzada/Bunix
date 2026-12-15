use lib;
use rt;

// Shows a picture full screen on the framebuffer. PPM files (binary P6, or
// ASCII P3) and uncompressed 24 or 32-bit BMP files are understood. The
// picture is drawn at the top left and clipped to the screen; the screen
// size comes from /proc/fb, which says "width height". Pixels are BGRA, as
// the framebuffer wants them.
type raw = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

let rawbuf = raw { data = 0, length = 0, capacity = 0 };
let rawpix = raw { data = 0, length = 0, capacity = 0 };
let src: []u8 = [];
let spos = 0z;
let rpos = 0z;
let is_p6 = true;
let maxval: u64 = 255;
let sw = 0z;
let sh = 0z;

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 1) {
		rt::println("usage: view <image.ppm|image.bmp>");
		rt::exit_with(1);
	};
	const path = words[0];
	if (!rt::exists(*(&path: *str))) {
		rt::print("view: cannot open ");
		rt::println(*(&path: *str));
		rt::exit_with(1);
	};
	const fsize = rt::filesize(*(&path: *str));
	if (fsize == 0) {
		rt::println("view: cannot read file");
		rt::exit_with(1);
	};
	const mem = rt::malloc((fsize: size) + 1);
	const base = match (mem) {
	case null =>
		rt::println("view: out of memory");
		rt::exit_with(1);
	case let q: *opaque =>
		yield q: uintptr;
	};
	const got = rt::readfile(*(&path: *str), bytes_of(base, (fsize: size) + 1));
	src = bytes_of(base, got);
	read_dims();
	let iw = 0z;
	let ih = 0z;
	let is_bmp = len(src) >= 2 && src[0] == ('B': u8) && src[1] == ('M': u8);
	if (!is_bmp) {
		spos = 0;
		const magic = next_token();
		if (lib::str_eq(magic, *(&"P6": *[]u8))) {
			is_p6 = true;
		} else if (lib::str_eq(magic, *(&"P3": *[]u8))) {
			is_p6 = false;
		} else {
			rt::println("view: not a PPM or BMP file");
			rt::exit_with(1);
		};
		iw = next_num(): size;
		ih = next_num(): size;
		maxval = next_num();
		if (is_p6) {
			// Exactly one whitespace byte separates the header from
			// the raster, and it is not part of the picture.
			rpos = spos;
			if (rpos < len(src) && src[rpos] == ('\r': u8)) {
				rpos += 1;
			};
			if (rpos < len(src)) {
				rpos += 1;
			};
		};
	} else {
		if (len(src) < 54 || u32le(src, 14) < 40) {
			rt::println("view: not a BMP file");
			rt::exit_with(1);
		};
		const w = u32le(src, 18): u32;
		const hraw = u32le(src, 22): u32;
		iw = (w: i32): size;
		if ((hraw: i32) < 0) {
			ih = (((hraw: i32)) * -1): size;
		} else {
			ih = hraw: size;
		};
		if (u32le(src, 30) != 0) {
			rt::println("view: compressed BMP not supported");
			rt::exit_with(1);
		};
	};
	if (iw == 0 || ih == 0) {
		rt::println("view: bad image size");
		rt::exit_with(1);
	};
	// The frame is the screen when there is one, else just the picture.
	let pw = iw;
	let ph = ih;
	if (sw > 0 && sh > 0) {
		pw = sw;
		ph = sh;
	};
	const pmem = rt::malloc(pw * ph * 4);
	const pbase = match (pmem) {
	case null =>
		rt::println("view: out of memory");
		rt::exit_with(1);
	case let q: *opaque =>
		yield q: uintptr;
	};
	const pix = bytes_pix(pbase, pw * ph * 4);
	for (let i = 0z; i < len(pix); i += 1) {
		pix[i] = 0;
	};
	if (is_bmp) {
		draw_bmp(pix, pw, ph, iw, ih);
	} else {
		draw_ppm(pix, pw, ph, iw, ih);
	};
	const written = rt::writefile("/dev/fb", pix);
	if (written == 0) {
		rt::println("view: no framebuffer");
		rt::exit_with(1);
	};
};

// A slice over memory this program owns, for buffers handed to the kernel.
// The file and the picture each need a header of their own, since a slice
// points at the header that describes it.
fn bytes_of(p: uintptr, n: size) []u8 = {
	rawbuf.data = p;
	rawbuf.length = n;
	rawbuf.capacity = n;
	return *(&rawbuf: *[]u8);
};

fn bytes_pix(p: uintptr, n: size) []u8 = {
	rawpix.data = p;
	rawpix.length = n;
	rawpix.capacity = n;
	return *(&rawpix: *[]u8);
};

// The screen size, from /proc/fb. Left at zero when there is no
// framebuffer to ask.
fn read_dims() void = {
	let buf: [32]u8 = [0...];
	const n = rt::readfile("/proc/fb", buf[..]);
	let at = 0z;
	let w: u64 = 0;
	let h: u64 = 0;
	for (at < n && (buf[at] == (' ': u8) || buf[at] == ('\n': u8))) {
		at += 1;
	};
	at += lib::number(buf[at..n], &w);
	for (at < n && (buf[at] == (' ': u8) || buf[at] == ('\n': u8))) {
		at += 1;
	};
	at += lib::number(buf[at..n], &h);
	sw = w: size;
	sh = h: size;
};

fn u32le(b: []u8, at: size) u64 = {
	if (at + 3 >= len(b)) {
		return 0;
	};
	let v: u64 = 0;
	for (let i = 0z; i < 4; i += 1) {
		v |= (b[at + i]: u64) << ((i * 8): u64);
	};
	return v;
};

// --- PPM reading -------------------------------------------------------

fn skip_space() void = {
	for (spos < len(src)) {
		const c = src[spos];
		if (c == (' ': u8) || c == ('\t': u8) || c == ('\n': u8)
				|| c == ('\r': u8)) {
			spos += 1;
		} else if (c == ('#': u8)) {
			// A comment runs to the end of its line.
			for (spos < len(src) && src[spos] != ('\n': u8)) {
				spos += 1;
			};
		} else {
			break;
		};
	};
};

fn next_token() []u8 = {
	skip_space();
	const start = spos;
	for (spos < len(src) && src[spos] != (' ': u8) && src[spos] != ('\t': u8)
			&& src[spos] != ('\n': u8) && src[spos] != ('\r': u8)) {
		spos += 1;
	};
	return src[start..spos];
};

fn next_num() u64 = {
	let v: u64 = 0;
	_ = lib::number(next_token(), &v);
	return v;
};

// One sample, scaled to a byte. Samples past the end of the file read as
// zero so a short file shows black rather than crashing.
fn sample() u8 = {
	let v: u64 = 0;
	if (is_p6) {
		if (maxval > 255) {
			if (rpos + 1 < len(src)) {
				v = ((src[rpos]: u64) << 8) | (src[rpos + 1]: u64);
			};
			rpos += 2;
		} else {
			if (rpos < len(src)) {
				v = src[rpos]: u64;
			};
			rpos += 1;
		};
	} else {
		v = next_num();
	};
	if (maxval == 255 || maxval == 0) {
		return v: u8;
	};
	if (maxval == 65535) {
		return (v >> 8): u8;
	};
	return ((v * 255) / maxval): u8;
};

fn set_px(pix: []u8, pw: size, x: size, y: size, r: u8, g: u8, b: u8) void = {
	const at = (y * pw + x) * 4;
	pix[at] = b;
	pix[at + 1] = g;
	pix[at + 2] = r;
	pix[at + 3] = (0xFF: u8);
};

fn draw_ppm(pix: []u8, pw: size, ph: size, iw: size, ih: size) void = {
	for (let y = 0z; y < ih; y += 1) {
		for (let x = 0z; x < iw; x += 1) {
			// Every sample is read in order, even ones that fall
			// outside the screen, so the raster stays in step.
			const r = sample();
			const g = sample();
			const b = sample();
			if (x < pw && y < ph) {
				set_px(pix, pw, x, y, r, g, b);
			};
		};
	};
};

// --- BMP reading -------------------------------------------------------

fn draw_bmp(pix: []u8, pw: size, ph: size, iw: size, ih: size) void = {
	const dataoff = u32le(src, 10): size;
	const bpp = u32le(src, 28);
	const top_down = (u32le(src, 22): u32): i32 < 0;
	// Rows are padded out to a multiple of four bytes.
	const stride = ((((bpp * (iw: u64)) + 31) / 32) * 4): size;
	for (let y = 0z; y < ih && y < ph; y += 1) {
		let row = ih - 1 - y;
		if (top_down) {
			row = y;
		};
		const base = dataoff + row * stride;
		for (let x = 0z; x < iw && x < pw; x += 1) {
			if (bpp == 32) {
				const at = base + x * 4;
				if (at + 3 < len(src)) {
					let al = src[at + 3];
					if (al == 0) {
						al = (0xFF: u8);
					};
					set_px_a(pix, pw, x, y, src[at],
						src[at + 1], src[at + 2], al);
				};
			} else if (bpp == 24) {
				const at = base + x * 3;
				if (at + 2 < len(src)) {
					set_px(pix, pw, x, y, src[at + 2],
						src[at + 1], src[at]);
				};
			};
		};
	};
};

fn set_px_a(pix: []u8, pw: size, x: size, y: size, b: u8, g: u8, r: u8,
		al: u8) void = {
	const at = (y * pw + x) * 4;
	pix[at] = b;
	pix[at + 1] = g;
	pix[at + 2] = r;
	pix[at + 3] = al;
};
