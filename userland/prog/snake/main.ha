use lib;
use rt;

// Snake, on the framebuffer. The snake is steered with the arrow keys or
// with w, a, s and d, every ninety milliseconds, and grows when it reaches
// the food. q or Ctrl-C ends the game and the score is printed; the last
// frame stays on the screen.
type raw = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

let rawbuf = raw { data = 0, length = 0, capacity = 0 };
let pixbase = 0: uintptr;
let sw = 0z;
let sh = 0z;
let cols = 0z;
let rows = 0z;
let ox = 0z;
let oy = 0z;
let sx: [4096]i32 = [0...];
let sy: [4096]i32 = [0...];
let snakelen = 0z;
let dx: i32 = 1;
let dy: i32 = 0;
let fx: i32 = 0;
let fy: i32 = 0;
let score: u64 = 0;
let rng: u64 = 1;
let escst = 0;

def CELL: size = 16;
def BG: u32 = 0xFF000000;
def SNAKE: u32 = 0xFF00C000;
def FOOD: u32 = 0xFFFF2020;
def WALL: u32 = 0xFF808080;

export @symbol("main") fn main() void = {
	read_dims();
	if (sw == 0 || sh == 0) {
		sw = 1024;
		sh = 768;
	};
	cols = sw / CELL - 2;
	rows = sh / CELL - 2;
	if (cols < 4 || rows < 4) {
		rt::println("snake: screen too small");
		rt::exit_with(1);
	};
	ox = (sw - cols * CELL) / 2;
	oy = (sh - rows * CELL) / 2;
	const mem = rt::malloc(sw * sh * 4);
	pixbase = match (mem) {
	case null =>
		rt::println("snake: out of memory");
		rt::exit_with(1);
	case let q: *opaque =>
		yield q: uintptr;
	};
	rng = (rt::millis() % 100000) + 12345;
	snakelen = 3;
	sx[0] = (cols / 2): i32;
	sy[0] = (rows / 2): i32;
	sx[1] = sx[0] - 1;
	sy[1] = sy[0];
	sx[2] = sx[0] - 2;
	sy[2] = sy[0];
	place_food();
	draw();
	present();
	let next = rt::millis() + 90;
	for (true) {
		if (poll_keys()) {
			finish();
		};
		if (rt::millis() >= next) {
			next = rt::millis() + 90;
			if (!move_snake()) {
				break;
			};
			draw();
			present();
		};
		rt::cop();
	};
	finish();
};

fn finish() never = {
	rt::print("score ");
	rt::printnum(score);
	rt::println("");
	rt::exit_with(0);
};

// A slice over memory this program owns, for buffers handed to the kernel.
fn bytes_of(p: uintptr, n: size) []u8 = {
	rawbuf.data = p;
	rawbuf.length = n;
	rawbuf.capacity = n;
	return *(&rawbuf: *[]u8);
};

// The screen size, from /proc/fb ("width height").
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

fn present() void = {
	_ = rt::writefile("/dev/fb", bytes_of(pixbase, sw * sh * 4));
};

fn rect(x: size, y: size, w: size, h: size, c: u32) void = {
	for (let j = 0z; j < h; j += 1) {
		if (y + j >= sh) {
			break;
		};
		for (let i = 0z; i < w; i += 1) {
			if (x + i >= sw) {
				break;
			};
			*((pixbase + (((y + j) * sw + x + i) * 4): uintptr): *u32) = c;
		};
	};
};

fn cell(x: i32, y: i32, inset: size, c: u32) void = {
	rect(ox + (x: size) * CELL + inset, oy + (y: size) * CELL + inset,
		CELL - inset * 2, CELL - inset * 2, c);
};

fn draw() void = {
	for (let i = 0z; i < sw * sh; i += 1) {
		*((pixbase + (i * 4): uintptr): *u32) = BG;
	};
	let pw = cols * CELL;
	let ph = rows * CELL;
	// The border is drawn just outside the playing cells.
	rect(ox - 8, oy - 8, pw + 16, 8, WALL);
	rect(ox - 8, oy + ph, pw + 16, 8, WALL);
	rect(ox - 8, oy, 8, ph, WALL);
	rect(ox + pw, oy, 8, ph, WALL);
	cell(fx, fy, 4, FOOD);
	for (let i = 0z; i < snakelen; i += 1) {
		cell(sx[i], sy[i], 1, SNAKE);
	};
};

// Drains every key that is waiting, without ever blocking. Arrow keys
// arrive as escape sequences, so a small state machine collects them over
// as many polls as it takes. Returns true when the player wants to quit.
fn poll_keys() bool = {
	for (true) {
		const c = rt::readchr();
		if (c == 0) {
			return false;
		};
		if (c == (3: u8) || c == ('q': u8)) {
			return true;
		};
		if (escst == 0) {
			if (c == (0x1B: u8)) {
				escst = 1;
			} else if (c == ('w': u8)) {
				set_dir(0, -1);
			} else if (c == ('s': u8)) {
				set_dir(0, 1);
			} else if (c == ('a': u8)) {
				set_dir(-1, 0);
			} else if (c == ('d': u8)) {
				set_dir(1, 0);
			};
		} else if (escst == 1) {
			escst = if (c == ('[': u8)) 2 else 0;
		} else {
			escst = 0;
			if (c == ('A': u8)) {
				set_dir(0, -1);
			} else if (c == ('B': u8)) {
				set_dir(0, 1);
			} else if (c == ('C': u8)) {
				set_dir(1, 0);
			} else if (c == ('D': u8)) {
				set_dir(-1, 0);
			};
		};
	};
};

// Turning straight back on itself is ignored, or the head would run into
// the neck at the next step.
fn set_dir(nx: i32, ny: i32) void = {
	if (snakelen > 1 && nx == -dx && ny == -dy) {
		return;
	};
	dx = nx;
	dy = ny;
};

// Advances the snake one cell. False means it hit a wall or itself.
fn move_snake() bool = {
	const nx = sx[0] + dx;
	const ny = sy[0] + dy;
	if (nx < 0 || ny < 0 || nx >= (cols: i32) || ny >= (rows: i32)) {
		return false;
	};
	let eat = nx == fx && ny == fy;
	// The tail cell is left behind as the snake moves, so it is only in
	// the way when the snake is about to grow.
	let lim = snakelen;
	if (!eat) {
		lim = snakelen - 1;
	};
	for (let i = 0z; i < lim; i += 1) {
		if (sx[i] == nx && sy[i] == ny) {
			return false;
		};
	};
	if (!eat) {
		for (let i = snakelen - 1; i > 0; i -= 1) {
			sx[i] = sx[i - 1];
			sy[i] = sy[i - 1];
		};
	} else if (snakelen < len(sx)) {
		for (let i = snakelen; i > 0; i -= 1) {
			sx[i] = sx[i - 1];
			sy[i] = sy[i - 1];
		};
		snakelen += 1;
		score += 1;
		place_food();
	};
	sx[0] = nx;
	sy[0] = ny;
	return true;
};

fn on_snake(x: i32, y: i32) bool = {
	for (let i = 0z; i < snakelen; i += 1) {
		if (sx[i] == x && sy[i] == y) {
			return true;
		};
	};
	return false;
};

fn place_food() void = {
	for (let t = 0; t < 200; t += 1) {
		fx = rnd(cols): i32;
		fy = rnd(rows): i32;
		if (!on_snake(fx, fy)) {
			return;
		};
	};
	// Fall back to the first free cell, in case the random tries were
	// unlucky or the board is nearly full.
	for (let yv: i32 = 0; yv < (rows: i32); yv += 1) {
		for (let xv: i32 = 0; xv < (cols: i32); xv += 1) {
			if (!on_snake(xv, yv)) {
				fx = xv;
				fy = yv;
				return;
			};
		};
	};
};

// A small linear generator kept in 31 bits, so the arithmetic stays well
// inside a u64 without relying on overflow wrapping.
fn rnd(n: size) size = {
	rng = (rng * 1103515245 + 12345) & 0x7fffffff;
	return (rng % (n: u64)): size;
};
