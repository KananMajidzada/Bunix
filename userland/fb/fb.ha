use rt;

// The framebuffer as a user program sees it: a shadow buffer in the process's
// own memory, copied to /dev/fb when a frame is ready. This is the drawing
// layer the window manager needs; it is the same picture as the kernel's fb,
// but none of it lives in the kernel.

export def CW: size = 12;
export def CH: size = 16;
export def BLACK: u32 = 0x000000;
export def WHITE: u32 = 0xFFFFFF;

let shadow: uintptr = 0;
let pitch: size = 0;
let fbw: size = 0;
let fbh: size = 0;
let cx0: size = 0;
let cy0: size = 0;
let cx1: size = 0;
let cy1: size = 0;

export fn active() bool = shadow != 0;
export fn width() size = fbw;
export fn height() size = fbh;

export fn init() void = {
	let buf: [32]u8 = [0...];
	const n = rt::readfile("/proc/fb", buf[..]);
	let w = 0z;
	let h = 0z;
	let at = 0z;
	for (at < n && (buf[at] == (' ': u8) || buf[at] == ('\n': u8))) {
		at += 1;
	};
	for (at < n && buf[at] >= ('0': u8) && buf[at] <= ('9': u8)) {
		w = (w * 10) + (buf[at] - ('0': u8)): size;
		at += 1;
	};
	for (at < n && (buf[at] == (' ': u8) || buf[at] == ('\n': u8))) {
		at += 1;
	};
	for (at < n && buf[at] >= ('0': u8) && buf[at] <= ('9': u8)) {
		h = (h * 10) + (buf[at] - ('0': u8)): size;
		at += 1;
	};
	if (w == 0 || h == 0) {
		return;
	};
	const bytes = w * h * 4;
	const pages = ((bytes + 4095z) / 4096z): u64;
	shadow = rt::page_alloc(pages);
	if (shadow == 0) {
		return;
	};
	for (let i = 0z; i < bytes; i += 1) {
		*((shadow + i): *u8) = 0;
	};
	fbw = w;
	fbh = h;
	pitch = w * 4;
	clip(0, 0, w, h);
};

export fn attach(p: uintptr, w: size, h: size) void = {
	shadow = p;
	fbw = w;
	fbh = h;
	pitch = w * 4;
	clip(0, 0, w, h);
};

export fn clip(x: size, y: size, w: size, h: size) void = {
	cx0 = if (x < fbw) x else fbw;
	cy0 = if (y < fbh) y else fbh;
	cx1 = if (x + w < fbw) x + w else fbw;
	cy1 = if (y + h < fbh) y + h else fbh;
};

export fn set(x: size, y: size, c: u32) void = {
	if (x >= cx0 && x < cx1 && y >= cy0 && y < cy1) {
		*((shadow + (y * pitch + x * 4): uintptr): *u32) = c;
	};
};

export fn fill(x: size, y: size, w: size, h: size, c: u32) void = {
	const x0 = if (x > cx0) x else cx0;
	const y0 = if (y > cy0) y else cy0;
	const x1 = if (x + w < cx1) x + w else cx1;
	const y1 = if (y + h < cy1) y + h else cy1;
	if (x0 >= x1) {
		return;
	};
	const n = x1 - x0;
	const pair = ((c: u64) << 32) | (c: u64);
	for (let j = y0; j < y1; j += 1) {
		const row = shadow + (j * pitch + x0 * 4): uintptr;
		let i = 0z;
		for (i + 1 < n) {
			*((row + (i * 4): uintptr): *u64) = pair;
			i += 2;
		};
		if (i < n) {
			*((row + (i * 4): uintptr): *u32) = c;
		};
	};
};

export fn blit(x: size, y: size, w: size, h: size, src: uintptr, spitch: size) void = {
	const x0 = if (x > cx0) x else cx0;
	const y0 = if (y > cy0) y else cy0;
	const x1 = if (x + w < cx1) x + w else cx1;
	const y1 = if (y + h < cy1) y + h else cy1;
	if (x0 >= x1) {
		return;
	};
	for (let j = y0; j < y1; j += 1) {
		const d = (shadow + (j * pitch + x0 * 4): uintptr): *opaque;
		const s = (src + ((j - y) * spitch + (x0 - x) * 4): uintptr): *opaque;
		rt::memcpy(d, s, (x1 - x0) * 4);
	};
};

fn glyph(ch: u8) *[5]u8 = {
	const c = if (ch < ' ' || ch > 0x7E) '?': u8 else ch;
	return &FONT[(c - ' '): size];
};

export fn cell(x: size, y: size, ch: u8, fg: u32, bg: u32) void = {
	if (x >= cx1 || y >= cy1 || x + CW <= cx0 || y + CH <= cy0) {
		return;
	};
	const g = glyph(ch);
	if (x < cx0 || y < cy0 || x + CW > cx1 || y + CH > cy1) {
		fill(x, y, CW, CH, bg);
		for (let c = 0z; c < 5; c += 1) {
			for (let r = 0z; r < 7; r += 1) {
				if (((g[c] >> r: u8) & 1) != 0) {
					fill(x + 1 + c * 2, y + 1 + r * 2, 2, 2, fg);
				};
			};
		};
		return;
	};
	const paper = ((bg: u64) << 32) | (bg: u64);
	const ink = ((fg: u64) << 32) | (fg: u64);
	for (let j = 0z; j < CH; j += 1) {
		const row = shadow + ((y + j) * pitch + x * 4): uintptr;
		const bit = if (j > 0 && j < 15) 1u8 << ((j - 1) / 2): u8 else 0u8;
		*(row: *u32) = bg;
		*((row + 44): *u32) = bg;
		for (let c = 0z; c < 5; c += 1) {
			*((row + (4 + c * 8): uintptr): *u64) =
				if ((g[c] & bit) != 0) ink else paper;
		};
	};
};

export fn text(x: size, y: size, s: str, fg: u32, bg: u32) void = {
	const b = *(&s: *[]u8);
	for (let i = 0z; i < len(b); i += 1) {
		cell(x + i * CW, y, b[i], fg, bg);
	};
};

type raw = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

// A slice view of memory the window manager owns. The syscall copies it
// before returning, so one shared header is enough.
let rawbuf = raw { data = 0, length = 0, capacity = 0 };
fn bytes(p: uintptr, n: size) []u8 = {
	rawbuf.data = p;
	rawbuf.length = n;
	rawbuf.capacity = n;
	return *(&rawbuf: *[]u8);
};

export fn present() void = {
	if (shadow == 0) {
		return;
	};
	_ = rt::writeat("/dev/fbpresent", bytes(shadow, pitch * fbh), 0);
};

export fn present_rect(x: size, y: size, w: size, h: size) void = {
	if (shadow == 0 || x >= fbw || y >= fbh || w == 0 || h == 0) {
		return;
	};
	let ww = w;
	let hh = h;
	if (x + ww > fbw) {
		ww = fbw - x;
	};
	if (y + hh > fbh) {
		hh = fbh - y;
	};
	const at = y * pitch + x * 4;
	// The shadow is tightly packed, so a rectangle is one run of bytes from
	// its first pixel to the end of its last row. Writing it in one call
	// keeps the card from ever seeing a frame that is only half there, and
	// avoids a system call for every single row.
	const count = (ww * 4) + ((hh - 1) * pitch);
	if (at + count > pitch * fbh) {
		return;
	};
	_ = rt::writeat("/dev/fbpresent", bytes(shadow + at, count), at: u64);
};
