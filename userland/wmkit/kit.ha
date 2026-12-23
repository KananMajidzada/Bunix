use fb;
use rt;

// kit: desktop window manager. Terminals are flat rectangles; drawing windows show program pixels.

export let exit_hook: nullable *fn() never = null;
export def MAXWIN: size = 6;
def MAXCOLS: size = 120;
def MAXROWS: size = 48;
def HIST: size = 256;
def SB: size = 12;
def CORNER: size = 20;
def MINCOLS: size = 16;
def MINROWS: size = 4;
export def NONE: size = 1000;

// Bao mode: windows tile instead of floating; focus is the big master pane.
export let tiling = false;
let bord: size = 4;
let head: size = 0;

export fn set_tiling(v: bool) void = {
	tiling = v;
	bord = if (v) 3 else 4;
	head = if (v) 22 else 0;
};

export fn nz_count() size = return nz;
export fn zlist_at(idx: size) size = return zlist[idx];
export fn set_focus(wi: size) void = {
	focus = wi;
};
export fn swap_zlist(a: size, b: size) void = {
	const ta = zlist[a];
	zlist[a] = zlist[b];
	zlist[b] = ta;
};
export fn close_window(wi: size) void = {
	if (wi >= MAXWIN || !wins[wi].used) {
		return;
	};
	stop(wi);
	delete_window(wi);
};

fn stop(wi: size) void = {
	if (wins[wi].graphic) {
		rt::kill(wins[wi].owner: u64);
		return;
	};
	const one: [1]u8 = [wi: u8];
	_ = rt::writefile("/dev/sessionkill", one[..]);
};
def BARH: size = 28;
let BAOBG: u32 = 0xC9C9C9;
let BARBG: u32 = 0xFFFFFF;
let ACCENT: u32 = 0x000000;

let DESKTOP: u32 = 0x777777;
let FRAME: u32 = 0x9EEEEE;
let FRAMEHI: u32 = 0x55AAAA;
let TRACK: u32 = 0x999999;
let THUMB: u32 = 0xFFFFFF;
let MENUSEL: u32 = 0x448844;
def BAND: u32 = 0xDD0000;

let WINDOW_BG: u32 = fb::WHITE;
let TERMFG: u32 = fb::BLACK;
let CURSORFG: u32 = fb::WHITE;
let CURSORBG: u32 = fb::BLACK;
let MENUBG: u32 = 0xEAFFEA;
let MENUFG: u32 = fb::BLACK;
let MENUSELFG: u32 = 0xEAFFEA;
let MENUBORDER: u32 = 0x88CC88;
let PTREDGE: u32 = fb::WHITE;
let PTRFILL: u32 = fb::BLACK;

def MI: size = 6;
def IH: size = 20;
// Drawing windows start at the program's own pixel size.
def GDEFW: size = 640;
def GDEFH: size = 400;

type act = enum u8 { NONE, NEW, RESIZE, MOVE, DELETE, HIDE, EXIT };

const MITEMS: [MI]str = ["New", "Resize", "Move", "Delete", "Hide", "Exit"];

def PW: size = 14;
def PH: size = 14;
def CUR_EDGE: u8 = 1;
def CUR_FILL: u8 = 2;

const CURS: [6][196]u8 = [
[
	1,1,1,1,1,1,1,1,1,0,0,0,0,0,
	1,2,2,2,2,2,2,2,1,0,0,0,0,0,
	1,2,2,2,2,2,2,2,1,0,0,0,0,0,
	1,2,2,2,2,1,1,1,1,0,0,0,0,0,
	1,2,2,2,2,2,1,1,0,0,0,0,0,0,
	1,2,2,1,2,2,2,1,1,0,0,0,0,0,
	1,2,2,1,1,2,2,2,1,1,0,0,0,0,
	1,2,2,1,1,1,2,2,2,1,1,0,0,0,
	1,1,1,1,0,1,1,2,2,2,1,1,0,0,
	0,0,0,0,0,0,1,1,2,2,2,1,1,0,
	0,0,0,0,0,0,0,1,1,2,2,2,1,1,
	0,0,0,0,0,0,0,0,1,1,2,2,2,1,
	0,0,0,0,0,0,0,0,0,1,1,2,1,1,
	0,0,0,0,0,0,0,0,0,0,1,1,1,0,
],
[
	0,0,0,0,1,1,1,1,1,0,0,0,0,0,
	0,0,0,0,1,2,2,2,1,0,0,0,0,0,
	0,0,0,0,1,2,2,2,1,0,0,0,0,0,
	0,0,0,0,1,2,2,2,1,0,0,0,0,0,
	1,1,1,1,1,2,2,2,1,1,1,1,1,0,
	1,2,2,2,2,2,2,2,2,2,2,2,1,0,
	1,2,2,2,2,2,2,2,2,2,2,2,1,0,
	1,2,2,2,2,2,2,2,2,2,2,2,1,0,
	1,1,1,1,1,2,2,2,1,1,1,1,1,0,
	0,0,0,0,1,2,2,2,1,0,0,0,0,0,
	0,0,0,0,1,2,2,2,1,0,0,0,0,0,
	0,0,0,0,1,2,2,2,1,0,0,0,0,0,
	0,0,0,0,1,1,1,1,1,0,0,0,0,0,
	0,0,0,0,0,0,0,0,0,0,0,0,0,0,
],
[
	1,1,1,1,1,1,0,1,1,1,1,1,1,0,
	1,2,2,2,2,1,0,1,2,2,2,2,1,0,
	1,2,2,1,1,1,0,1,1,1,2,2,1,0,
	1,2,1,2,1,1,0,1,1,2,1,2,1,0,
	1,2,1,1,2,1,1,1,2,1,1,2,1,0,
	1,1,1,1,1,2,1,2,1,1,1,1,1,0,
	0,0,0,0,1,1,2,1,1,0,0,0,0,0,
	1,1,1,1,1,2,1,2,1,1,1,1,1,0,
	1,2,1,1,2,1,1,1,2,1,1,2,1,0,
	1,2,1,2,1,1,0,1,1,2,1,2,1,0,
	1,2,2,1,1,1,0,1,1,1,2,2,1,0,
	1,2,2,2,2,1,0,1,2,2,2,2,1,0,
	1,1,1,1,1,1,0,1,1,1,1,1,1,0,
	0,0,0,0,0,0,0,0,0,0,0,0,0,0,
],
[
	0,0,0,0,0,1,1,1,0,0,0,0,0,0,
	0,0,0,0,1,1,2,1,1,0,0,0,0,0,
	0,0,0,1,1,2,2,2,1,1,0,0,0,0,
	0,0,1,1,2,2,2,2,2,1,1,0,0,0,
	0,1,1,2,1,1,2,1,1,2,1,1,0,0,
	1,1,2,2,1,1,2,1,1,2,2,1,1,0,
	1,2,2,2,2,2,2,2,2,2,2,2,1,0,
	1,1,2,2,1,1,2,1,1,2,2,1,1,0,
	0,1,1,2,1,1,2,1,1,2,1,1,0,0,
	0,0,1,1,2,2,2,2,2,1,1,0,0,0,
	0,0,0,1,1,2,2,2,1,1,0,0,0,0,
	0,0,0,0,1,1,2,1,1,0,0,0,0,0,
	0,0,0,0,0,1,1,1,0,0,0,0,0,0,
	0,0,0,0,0,0,0,0,0,0,0,0,0,0,
],
[
	0,0,1,1,1,1,1,1,1,1,1,0,0,0,
	0,1,1,2,2,2,2,2,2,2,1,1,0,0,
	1,1,2,2,2,2,2,2,2,2,2,1,1,0,
	1,2,2,2,2,2,2,2,2,2,2,2,1,0,
	1,2,1,1,1,2,2,2,1,1,1,2,1,0,
	1,2,1,0,1,2,2,2,1,0,1,2,1,0,
	1,2,1,1,1,2,2,2,1,1,1,2,1,0,
	1,2,2,2,2,2,1,2,2,2,2,2,1,0,
	1,1,2,2,2,2,1,2,2,2,2,1,1,0,
	0,1,1,2,2,2,2,2,2,2,1,1,0,0,
	0,0,1,2,1,2,1,2,1,2,1,0,0,0,
	0,0,1,2,1,2,1,2,1,2,1,0,0,0,
	0,0,1,1,1,1,1,1,1,1,1,0,0,0,
	0,0,0,0,0,0,0,0,0,0,0,0,0,0,
],
[
	0,0,0,0,1,1,2,1,1,0,0,0,0,0,
	0,0,1,1,2,2,2,2,2,1,1,0,0,0,
	0,1,1,2,2,1,2,1,2,2,1,1,0,0,
	0,1,2,1,1,1,2,1,1,1,2,1,0,0,
	1,2,2,1,0,1,2,1,0,1,2,2,1,0,
	1,2,1,1,1,1,2,1,1,1,1,2,1,0,
	2,2,2,2,2,2,2,2,2,2,2,2,2,0,
	1,2,1,1,1,1,2,1,1,1,1,2,1,0,
	1,2,2,1,0,1,2,1,0,1,2,2,1,0,
	0,1,2,1,1,1,2,1,1,1,2,1,0,0,
	0,1,1,2,2,1,2,1,2,2,1,1,0,0,
	0,0,1,1,2,2,2,2,2,1,1,0,0,0,
	0,0,0,0,1,1,2,1,1,0,0,0,0,0,
	0,0,0,0,0,0,0,0,0,0,0,0,0,0,
],
];

type win = struct {
	used: bool,
	hidden: bool,
	wx: size, wy: size, ww: size, wh: size,
	cols: size, rows: size,
	total: size, top: size, crow: size, ccol: size,
	graphic: bool,
	gw: size, gh: size,
	sw: size, sh: size,
	gname: [16]u8, gnlen: size,
	owner: size,
	gterm: size,
	esc: int,
	param: [16]u8, nparam: size,
	lo: size,
	hi: size,
};

type rect = struct {
	x: size, y: size, w: size, h: size,
};

type canvas = struct {
	surf: size,
	pixels: uintptr,
	shown: uintptr,
	room: size,
};

let pics: [MAXWIN]canvas = [canvas { ... }...];

let on = false;
let wins: [MAXWIN]win = [win { ... }...];
let bufs: [MAXWIN * HIST * MAXCOLS]u8 = [0...];
let zlist: [MAXWIN]size = [0...];
let nz = 0z;
let focus: size = NONE;

let mx = 0z;
let my = 0z;
let lastbtn: u8 = 0;
let appbtn: u8 = 0;
let ownbtn: u8 = 0;
let shape: size = ARROW;

def ARROW: size = 0;
def CROSS: size = 1;
def SIZE: size = 2;
def MOVE: size = 3;

let grab: u8 = 0;
let gwin: size = NONE;
let gedge: u8 = 0;
let gox = 0z;
let goy = 0z;
let gat = rect { ... };
let grx = 0z;
let gry = 0z;
let band = rect { ... };
let picked = false;
let loose = false;
let moved = false;
let sbdrag = false;
let sbwin: size = NONE;

let menu_open = false;
let menu_ready = false;
let menu_sel = -1;
let menu_x = 0z;
let menu_y = 0z;
let picking: act = act::NONE;

def MAXDIRT: size = 24;
let dirt: [MAXDIRT]rect = [rect { ... }...];
let ndirt: size = 0;

// Focused window: keystrokes go here.
export fn focus_win() size = return focus;

// Window a thread's text goes to; NONE uses the focused window.
let out_win: size = NONE;

// The scheduler calls this on every thread switch.
export fn set_out_win(wi: size) void = {
	out_win = wi;
};

// Target for a thread's words; drawing windows write to their own terminal.
let feedwin: size = NONE;

// A forwarded byte lands in the window the kernel names.
export fn feed(wi: size, ch: u8) void = {
	feedwin = wi;
	putc(ch);
	feedwin = NONE;
};

export fn out_target() size = {
	if (feedwin != NONE) {
		return feedwin;
	};
	let wi = if (out_win != NONE && out_win < MAXWIN && wins[out_win].used) {
		yield out_win;
	} else {
		yield focus;
	};
	if (wi != NONE && wi < MAXWIN && wins[wi].used && wins[wi].graphic) {
		const t = wins[wi].gterm;
		return if (t != NONE && t < MAXWIN && wins[t].used && !wins[t].graphic) {
			yield t;
		} else {
			yield NONE;
		};
	};
	return wi;
};

// The size of the picture the running thread draws into, in pixels, and zero
// by zero for a thread that draws at the screen itself - which is how a
// program is told it has no window of its own.
export fn gfx_dims(wi: size, w: *size, h: *size) void = {
	*w = 0;
	*h = 0;
	if (is_graphic(wi)) {
		*w = wins[wi].gw;
		*h = wins[wi].gh;
	};
};

export fn is_graphic(wi: size) bool = wi < MAXWIN && wins[wi].used
	&& wins[wi].graphic;

export fn gfx_pointer(x: *size, y: *size) void = {
	if (!is_graphic(focus)) {
		return;
	};
	const w = &wins[focus];
	*x = clampv(mx: int - (w.wx + bord): int, 0, w.gw: int - 1): size;
	*y = clampv(my: int - (w.wy + head + bord): int, 0,
		w.gh: int - 1): size;
};

// The shared surface behind the drawing window, handed to the program that
// owns it when the compositor answers its /dev/win request.
export fn gfx_surface(wi: size) size = if (is_graphic(wi)) pics[wi].surf else 0;

// Set when a window is created after boot, so the shell knows to greet the new
// terminal. Cleared by take_fresh once the prompt has been drawn.
let fresh = false;

export fn take_fresh() bool = {
	if (!fresh) {
		return false;
	};
	fresh = false;
	return true;
};

export fn active() bool = {
	return on;
};

fn slen(s: str) size = len(*(&s: *[]u8));

fn base(wi: size) size = wi * HIST * MAXCOLS;
fn at(wi: size, li: size, c: size) size = base(wi) + li * MAXCOLS + c;

fn tile_place(wi: size, x: size, y: size, w: size, h: size) void = {
	wins[wi].wx = x;
	wins[wi].wy = y;
	if (wins[wi].graphic) {
		const cw = if (w > 2 * bord) w - 2 * bord else 16z;
		const ch = if (h > head + 2 * bord) h - head - 2 * bord else 16z;
		if (wins[wi].gw != cw || wins[wi].gh != ch) {
			_ = galloc(wi, cw, ch);
		};
		glayout(wi);
		return;
	};
	if (w > 2 * bord + SB + fb::CW) {
		wins[wi].cols = clampv(((w - 2 * bord - SB) / fb::CW): int,
			MINCOLS: int, MAXCOLS: int): size;
	};
	if (h > head + 2 * bord + fb::CH) {
		wins[wi].rows = clampv(((h - head - 2 * bord) / fb::CH): int,
			MINROWS: int, MAXROWS: int): size;
	};
	layout(wi);
	wins[wi].ww = w;
	wins[wi].wh = h;
};

// Puts every window in its tile: the focused one is the master pane on the
// left, the rest stack on the right. Resized terminals keep their text.
export fn retile() void = {
	if (!tiling || !on) {
		return;
	};
	let order: [MAXWIN]size = [NONE...];
	let n = 0z;
	if (focus != NONE && focus < MAXWIN && wins[focus].used) {
		order[n] = focus;
		n += 1;
	};
	for (let i = 0z; i < MAXWIN; i += 1) {
		if (wins[i].used && i != focus) {
			order[n] = i;
			n += 1;
		};
	};
	if (n == 0) {
		return;
	};
	const W = fb::width();
	const H = fb::height() - BARH;
	if (n == 1) {
		tile_place(order[0], 0, BARH, W, H);
	} else {
		const mw = W * 3 / 5;
		tile_place(order[0], 0, BARH, mw, H);
		for (let i = 1z; i < n; i += 1) {
			const sh = H / (n - 1);
			let y = BARH + (i - 1) * sh;
			let hh = sh;
			if (i == n - 1) {
				hh = BARH + H - y;
			};
			tile_place(order[i], mw, y, W - mw, hh);
		};
	};
	damage_all();
};

let barbuf: [24]u8 = [0...];

fn draw_bar() void = {
	const W = fb::width();
	fb::fill(0, 0, W, BARH, BARBG);
	fb::fill(0, BARH - 1, W, 1, (0xB0B0B0: u32));
	fb::text(8, 6, "bao", ACCENT, BARBG);
	let x = 64z;
	for (let i = 0z; i < MAXWIN; i += 1) {
		if (!wins[i].used) {
			continue;
		};
		let nb = 0z;
		barbuf[nb] = ('0': u8) + ((i + 1): u8);
		nb += 1;
		barbuf[nb] = (' ': u8);
		nb += 1;
		const tt = title_of(i);
		const tb = *(&tt: *[]u8);
		for (let j = 0z; j < len(tb) && nb < len(barbuf) - 1; j += 1) {
			barbuf[nb] = tb[j];
			nb += 1;
		};
		const tw = (nb + 2) * fb::CW;
		if (i == focus) {
			fb::fill(x, 2, tw, BARH - 4, ACCENT);
			fb::text(x + fb::CW, 6, *(&barbuf[..nb]: *str), fb::WHITE, ACCENT);
		} else {
			fb::text(x + fb::CW, 6, *(&barbuf[..nb]: *str), (0x3B3B3B: u32), BARBG);
		};
		x += tw + 8;
		if (x > W - 80) {
			break;
		};
	};
};

fn layout(wi: size) void = {
	wins[wi].ww = wins[wi].cols * fb::CW + 2 * bord + SB;
	wins[wi].wh = head + 2 * bord + wins[wi].rows * fb::CH;
};

fn sbx(wi: size) size = wins[wi].wx + bord
	+ (if (tiling) wins[wi].cols * fb::CW else 0z);
fn textx(wi: size) size = wins[wi].wx + bord + (if (tiling) 0z else SB);
fn sby(wi: size) size = wins[wi].wy + head + bord;

fn clamp(n: int, hi: int) int = {
	if (n < 0) {
		return 0;
	};
	if (n > hi) {
		return hi;
	};
	return n;
};

fn clampv(v: int, lo: int, hi: int) int = {
	if (v < lo) {
		return lo;
	};
	if (v > hi) {
		return hi;
	};
	return v;
};

fn drawn(wi: size) rect = {
	if (wins[wi].hidden) {
		return rect { x = wins[wi].wx, y = wins[wi].wy, w = wins[wi].ww, h = head };
	};
	return rect { x = wins[wi].wx, y = wins[wi].wy, w = wins[wi].ww, h = wins[wi].wh };
};

fn content(wi: size) rect = rect {
	x = wins[wi].wx + bord,
	y = wins[wi].wy + head + bord,
	w = wins[wi].ww - 2 * bord,
	h = wins[wi].wh - head - 2 * bord,
};

fn on_screen(wi: size) bool = wins[wi].used && (tiling || !wins[wi].hidden);

fn joined(a: *rect, b: *rect) rect = {
	const x = if (a.x < b.x) a.x else b.x;
	const y = if (a.y < b.y) a.y else b.y;
	const x1 = if (a.x + a.w > b.x + b.w) a.x + a.w else b.x + b.w;
	const y1 = if (a.y + a.h > b.y + b.h) a.y + a.h else b.y + b.h;
	return rect { x = x, y = y, w = x1 - x, h = y1 - y };
};

fn damage(r: rect) void = {
	if (r.x >= fb::width() || r.y >= fb::height() || r.w == 0 || r.h == 0) {
		return;
	};
	if (r.x + r.w > fb::width()) {
		r.w = fb::width() - r.x;
	};
	if (r.y + r.h > fb::height()) {
		r.h = fb::height() - r.y;
	};
	for (let i = 0z; i < ndirt; i += 1) {
		const u = joined(&dirt[i], &r);
		if (ndirt == MAXDIRT
				|| u.w * u.h <= dirt[i].w * dirt[i].h + r.w * r.h) {
			dirt[i] = u;
			return;
		};
	};
	dirt[ndirt] = r;
	ndirt += 1;
};

fn damage_all() void = {
	ndirt = 0;
	damage(rect { x = 0, y = 0, w = fb::width(), h = fb::height() });
};

fn mark(wi: size, li: size) void = {
	if (wins[wi].lo > li) {
		wins[wi].lo = li;
	};
	if (wins[wi].hi < li + 1) {
		wins[wi].hi = li + 1;
	};
};

fn mark_all(wi: size) void = {
	wins[wi].lo = 0;
	wins[wi].hi = HIST;
};

let titlebuf: [16]u8 = [0...];

fn title_of(wi: size) str = {
	if (!wins[wi].graphic) {
		return "term";
	};
	const n = wins[wi].gnlen;
	for (let i = 0z; i < n; i += 1) {
		titlebuf[i] = wins[wi].gname[i];
	};
	return *(&titlebuf[..n]: *str);
};

fn set_name(wi: size, name: []u8) void = {
	let n = len(name);
	if (n > 15) {
		n = 15;
	};
	if (n == 0) {
		wins[wi].gname[0] = 'a': u8;
		wins[wi].gname[1] = 'p': u8;
		wins[wi].gname[2] = 'p': u8;
		wins[wi].gnlen = 3;
		return;
	};
	for (let i = 0z; i < n; i += 1) {
		wins[wi].gname[i] = name[i];
	};
	wins[wi].gnlen = n;
};

// The frame that goes around a picture of the given size.
fn glayout(wi: size) void = {
	wins[wi].ww = wins[wi].gw + 2 * bord;
	wins[wi].wh = head + 2 * bord + wins[wi].gh;
};

fn galloc(wi: size, w: size, h: size) bool = {
	const full = fb::width() * fb::height();
	if (w < 16 || h < 16 || w > fb::width() || h > fb::height()) {
		return false;
	};
	const c = &pics[wi];
	if (c.surf == 0) {
		const id = rt::surface_new(fb::width(), fb::height()): size;
		if (id == 0) {
			return false;
		};
		c.pixels = rt::surface_map(id);
		if (c.pixels == 0) {
			rt::surface_release(id);
			return false;
		};
		c.surf = id;
	};
	if (c.room < w * h) {
		const n = if (c.room == 0) w * h else full;
		const p = rt::page_alloc(((n * 4 + 4095) / 4096): u64);
		if (p == 0) {
			return false;
		};
		c.shown = p;
		c.room = n;
		wins[wi].sw = 0;
		wins[wi].sh = 0;
	};
	wins[wi].gw = w;
	wins[wi].gh = h;
	return true;
};

fn show(wi: size) void = {
	if (on_screen(wi) && !wins[wi].hidden) {
		damage(content(wi));
	};
};

export fn surface_show(surf: size, w: size, h: size) bool = {
	for (let i = 0z; i < MAXWIN; i += 1) {
		if (is_graphic(i) && pics[i].surf == surf) {
			if (w * h > pics[i].room) {
				return false;
			};
			rt::memcpy(pics[i].shown: *opaque, pics[i].pixels: *opaque,
				w * h * 4);
			wins[i].sw = w;
			wins[i].sh = h;
			show(i);
			return true;
		};
	};
	return false;
};

export fn frame_room(wi: size, off: u64) size = {
	if (!is_graphic(wi)) {
		return 0;
	};
	const total = wins[wi].gw * wins[wi].gh * 4;
	return if (off < total: u64) total - off: size else 0;
};

export fn frame_at(wi: size, off: u64) uintptr = pics[wi].shown + off: uintptr;

export fn frame_ready(wi: size) void = {
	wins[wi].sw = wins[wi].gw;
	wins[wi].sh = wins[wi].gh;
	show(wi);
};

export fn text_size(wi: size, rows: *size, cols: *size) void = {
	const term = wins[wi].used && !wins[wi].graphic;
	*rows = if (term) wins[wi].rows else 0;
	*cols = if (term) wins[wi].cols else 0;
};

// Makes a drawing window for a program that asked for one by writing its name
// to /dev/win, and hands it over: the window is focused at once, so keys and
// pointer belong to the program, while the program's own words keep going to
// the terminal it started in. NONE when there is no screen or no room.
export fn claim_gfx(name: []u8, id: size, from: size) size = {
	if (!on) {
		return NONE;
	};
	// Asking twice gives the same window; only the name changes.
	for (let i = 0z; i < MAXWIN; i += 1) {
		if (is_graphic(i) && wins[i].owner == id) {
			set_name(i, name);
			return i;
		};
	};
	let wi = NONE;
	for (let i = 0z; i < MAXWIN; i += 1) {
		if (!wins[i].used) {
			wi = i;
			break;
		};
	};
	if (wi == NONE) {
		return NONE;
	};
	wins[wi].used = true;
	wins[wi].hidden = false;
	wins[wi].cols = 0;
	wins[wi].rows = 0;
	wins[wi].total = 1;
	wins[wi].top = 0;
	wins[wi].crow = 0;
	wins[wi].ccol = 0;
	wins[wi].graphic = true;
	wins[wi].sw = 0;
	wins[wi].sh = 0;
	wins[wi].owner = id;
	wins[wi].gterm = if (from == wi) NONE else from;
	set_name(wi, name);
	if (!galloc(wi, GDEFW, GDEFH)) {
		wins[wi].used = false;
		return NONE;
	};
	glayout(wi);
	// Over the middle of the screen, where the picture is easy to look at.
	wins[wi].wx = (fb::width() - wins[wi].ww) / 2;
	wins[wi].wy = (fb::height() - wins[wi].wh) / 2;
	set_current(wi);
	appbtn = 0;
	retile();
	return wi;
};

export fn release_owner(id: size, wi: size) void = {
	if (wi >= MAXWIN || !wins[wi].used || wins[wi].owner != id) {
		return;
	};
	close_window(wi);
	appbtn = 0;
	if (out_win != NONE && !wins[out_win].used) {
		out_win = NONE;
	};
};

fn outline(r: *rect, n: size, c: u32) void = {
	fb::fill(r.x, r.y, r.w, n, c);
	fb::fill(r.x, r.y + r.h - n, r.w, n, c);
	fb::fill(r.x, r.y, n, r.h, c);
	fb::fill(r.x + r.w - n, r.y, n, r.h, c);
};

fn damage_outline(r: *rect, n: size) void = {
	damage(rect { x = r.x, y = r.y, w = r.w, h = n });
	damage(rect { x = r.x, y = r.y + r.h - n, w = r.w, h = n });
	damage(rect { x = r.x, y = r.y, w = n, h = r.h });
	damage(rect { x = r.x + r.w - n, y = r.y, w = n, h = r.h });
};

fn halfway(a: u32, b: u32) u32 = (a & b) + (((a ^ b) >> 1) & 0x7F7F7F);

fn line(wi: size, r: size) void = {
	const li = wins[wi].top + r;
	const fg = if (tiling || wi == focus) TERMFG
		else halfway(TERMFG, WINDOW_BG);
	const y = sby(wi) + r * fb::CH;
	for (let c = 0z; c < wins[wi].cols; c += 1) {
		const ch = if (li < HIST) bufs[at(wi, li, c)] else ' ': u8;
		fb::cell(textx(wi) + c * fb::CW, y, ch, fg, WINDOW_BG);
	};
};

fn draw_tcursor(wi: size) void = {
	const cw = wins[wi].crow;
	if (cw < wins[wi].top || cw >= wins[wi].top + wins[wi].rows) {
		return;
	};
	if (wins[wi].ccol >= wins[wi].cols) {
		return;
	};
	const r = cw - wins[wi].top;
	fb::cell(textx(wi) + wins[wi].ccol * fb::CW, sby(wi) + r * fb::CH,
		bufs[at(wi, cw, wins[wi].ccol)], CURSORFG, CURSORBG);
};

fn draw_scrollbar(wi: size) void = {
	const sh = wins[wi].rows * fb::CH;
	const w = if (tiling) SB else SB - 2;
	fb::fill(sbx(wi), sby(wi), w, sh, TRACK);
	if (wins[wi].total > wins[wi].rows) {
		let th = sh * wins[wi].rows / wins[wi].total;
		if (th < 20) {
			th = 20;
		};
		if (th > sh) {
			th = sh;
		};
		const span = sh - th;
		const maxtop = wins[wi].total - wins[wi].rows;
		let ty = if (span > 0) sby(wi) + span * wins[wi].top / maxtop
			else sby(wi);
		// The view can be one line past where the thumb belongs right after
		// a resize (the size clamp in apply_size runs before the next
		// write), and a thumb drawn past the track would spill over the
		// frame and the desktop.
		if (ty > sby(wi) + span) {
			ty = sby(wi) + span;
		};
		fb::fill(sbx(wi) + 1, ty, w - 2, th, THUMB);
	};
};

fn draw_shade(wi: size) void = {
	const w = &wins[wi];
	fb::fill(w.wx, w.wy, w.ww, head, TILEBG);
	fb::fill(w.wx, w.wy + head - bord, w.ww, bord, TILEIDLE);
	fb::text(w.wx + 6, w.wy + 3, title_of(wi), TILEFG, TILEBG);
};

def TILEBG: u32 = 0xDCDCDC;
def TILEFG: u32 = 0x3B3B3B;
def TILEIDLE: u32 = 0xB0B0B0;

fn draw_window(wi: size) void = {
	if (wins[wi].hidden) {
		draw_shade(wi);
		return;
	};
	const w = &wins[wi];
	const mine = wi == focus;
	if (tiling) {
		const bg = if (mine) ACCENT else TILEBG;
		fb::fill(w.wx, w.wy, w.ww, head, bg);
		fb::text(w.wx + 6, w.wy + 3, title_of(wi),
			if (mine) fb::WHITE else TILEFG, bg);
	};
	const edge = if (tiling) (if (mine) ACCENT else TILEIDLE)
		else if (mine) FRAMEHI else FRAME;
	const r = rect { x = w.wx, y = w.wy + head, w = w.ww, h = w.wh - head };
	outline(&r, bord, edge);
	const c = content(wi);
	if (w.graphic) {
		const sw = if (w.sw < c.w) w.sw else c.w;
		const sh = if (w.sh < c.h) w.sh else c.h;
		fb::blit(c.x, c.y, sw, sh, pics[wi].shown, w.sw * 4);
		fb::fill(c.x + sw, c.y, c.w - sw, sh, WINDOW_BG);
		fb::fill(c.x, c.y + sh, c.w, c.h - sh, WINDOW_BG);
		return;
	};
	fb::fill(c.x, c.y, c.w, c.h, WINDOW_BG);
	for (let i = 0z; i < w.rows; i += 1) {
		line(wi, i);
	};
	draw_scrollbar(wi);
	if (mine) {
		draw_tcursor(wi);
	};
};

fn menu_count() size = {
	let n = MI;
	for (let i = 0z; i < nz && !tiling; i += 1) {
		if (wins[zlist[i]].hidden) {
			n += 1;
		};
	};
	return n;
};

fn hidden_at(k: size) size = {
	let n = 0z;
	for (let i = 0z; i < nz; i += 1) {
		if (wins[zlist[i]].hidden) {
			if (n == k) {
				return zlist[i];
			};
			n += 1;
		};
	};
	return NONE;
};

let itembuf: [24]u8 = [0...];

fn item_name(i: size) str = {
	if (i < MI) {
		return MITEMS[i];
	};
	const wi = hidden_at(i - MI);
	const t = title_of(wi);
	const b = *(&t: *[]u8);
	itembuf[..len(b)] = b;
	itembuf[len(b)] = ' ';
	itembuf[len(b) + 1] = '1' + wi: u8;
	return *(&itembuf[..len(b) + 2]: *str);
};

fn menu_rect() rect = rect {
	x = menu_x, y = menu_y, w = menu_w(), h = menu_h(),
};

fn draw_menu() void = {
	const m = menu_rect();
	fb::fill(m.x, m.y, m.w, m.h, MENUBG);
	outline(&m, 2, MENUBORDER);
	for (let i = 0z; i < menu_count(); i += 1) {
		const y = m.y + 4 + i * IH;
		const sel = i: int == menu_sel;
		const bg = if (sel) MENUSEL else MENUBG;
		fb::fill(m.x + 2, y, m.w - 4, IH, bg);
		fb::text(m.x + 8, y + 2, item_name(i),
			if (sel) MENUSELFG else MENUFG, bg);
	};
};

fn pointer_rect() rect = {
	const hot = if (shape == ARROW) 0z else 6z;
	const x = if (mx > hot) mx - hot else 0z;
	const y = if (my > hot) my - hot else 0z;
	return rect { x = x, y = y, w = PW, h = PH };
};

let unseen: bool = false;

export fn hide_pointer(yes: bool) void = {
	if (unseen != yes) {
		unseen = yes;
		damage(pointer_rect());
	};
};

fn draw_pointer() void = {
	if (unseen) {
		return;
	};
	const hot = if (shape == ARROW) 0z else 6z;
	for (let j = 0z; j < PH; j += 1) {
		for (let i = 0z; i < PW; i += 1) {
			const c = CURS[shape][j * PW + i];
			if (c != 0 && mx + i >= hot && my + j >= hot) {
				fb::set(mx + i - hot, my + j - hot,
					if (c == CUR_EDGE) PTREDGE else PTRFILL);
			};
		};
	};
};

fn meets(a: *rect, b: *rect) bool = a.x < b.x + b.w && b.x < a.x + a.w
	&& a.y < b.y + b.h && b.y < a.y + a.h;

fn covers(a: *rect, b: *rect) bool = a.x <= b.x && a.y <= b.y
	&& a.x + a.w >= b.x + b.w && a.y + a.h >= b.y + b.h;

fn paint(r: *rect) void = {
	fb::clip(r.x, r.y, r.w, r.h);
	let from = nz;
	for (from > 0) {
		const d = drawn(zlist[from - 1]);
		if (on_screen(zlist[from - 1]) && covers(&d, r)) {
			break;
		};
		from -= 1;
	};
	if (from == 0) {
		fb::fill(r.x, r.y, r.w, r.h, if (tiling) BAOBG else DESKTOP);
		if (tiling) {
			draw_bar();
		};
	} else {
		from -= 1;
	};
	for (let i = from; i < nz; i += 1) {
		const d = drawn(zlist[i]);
		if (on_screen(zlist[i]) && meets(&d, r)) {
			draw_window(zlist[i]);
		};
	};
	if (grab > 1) {
		outline(&band, 2, BAND);
	};
	if (menu_open) {
		draw_menu();
	};
	draw_pointer();
	fb::present_rect(r.x, r.y, r.w, r.h);
};

fn menu_w() size = {
	let n = 0z;
	for (let i = 0z; i < menu_count(); i += 1) {
		const l = slen(item_name(i));
		if (l > n) {
			n = l;
		};
	};
	return n * fb::CW + 16;
};

fn menu_h() size = menu_count() * IH + 8;

fn menu_hit(x: size, y: size) int = {
	const mw = menu_w();
	const mh = menu_h();
	if (x < menu_x || x >= menu_x + mw || y < menu_y || y >= menu_y + mh) {
		return -1;
	};
	let rel = y - menu_y;
	if (rel < 4) {
		rel = 4;
	};
	const i = ((rel - 4) / IH): int;
	if (i < 0 || i >= menu_count(): int) {
		return -1;
	};
	return i;
};

fn find_at(x: size, y: size) size = {
	const p = rect { x = x, y = y, w = 1, h = 1 };
	for (let i = nz; i > 0; i -= 1) {
		const d = drawn(zlist[i - 1]);
		if (on_screen(zlist[i - 1]) && covers(&d, &p)) {
			return zlist[i - 1];
		};
	};
	return NONE;
};

fn edge_of(wi: size, x: size, y: size) u8 = {
	const p = rect { x = x, y = y, w = 1, h = 1 };
	const c = content(wi);
	if (covers(&c, &p)) {
		return 0;
	};
	const w = &wins[wi];
	let e: u8 = 0;
	if (x < w.wx + CORNER) {
		e |= 1;
	} else if (x >= w.wx + w.ww - CORNER) {
		e |= 2;
	};
	if (y < w.wy + CORNER) {
		e |= 4;
	} else if (y >= w.wy + w.wh - CORNER) {
		e |= 8;
	};
	return e;
};

fn raise(wi: size) void = {
	let k = 0z;
	for (let i = 0z; i < nz; i += 1) {
		if (zlist[i] != wi) {
			zlist[k] = zlist[i];
			k += 1;
		};
	};
	zlist[k] = wi;
	nz = k + 1;
};

fn set_current(wi: size) void = {
	if (wi == focus && nz > 0 && zlist[nz - 1] == wi) {
		return;
	};
	if (focus != NONE) {
		damage(drawn(focus));
	};
	raise(wi);
	focus = wi;
	damage(drawn(wi));
};

fn blank(wi: size) void = {
	for (let i = 0z; i < HIST * MAXCOLS; i += 1) {
		bufs[base(wi) + i] = (' ': u8);
	};
};

export fn flush() void = {
	for (let i = 0z; i < MAXWIN; i += 1) {
		const w = &wins[i];
		const lo = if (w.lo > w.top) w.lo - w.top else 0z;
		const hi = if (w.hi > w.top + w.rows) w.rows
			else if (w.hi > w.top) w.hi - w.top else 0z;
		w.lo = HIST;
		w.hi = 0;
		if (!on_screen(i) || w.hidden || w.graphic || lo >= hi) {
			continue;
		};
		const c = content(i);
		damage(rect {
			x = c.x,
			y = c.y + lo * fb::CH,
			w = c.w,
			h = (hi - lo) * fb::CH,
		});
	};
	for (let i = 0z; i < ndirt; i += 1) {
		paint(&dirt[i]);
	};
	ndirt = 0;
};

// Set by the kernel. A terminal window is no use without something running in
// it, so making one asks for a shell to be started there.
export let new_win_hook: nullable *fn(wi: size) size = null;

// True while begin() is making the very first window, which must not ask for a
// shell because the kernel is already about to start one. A desktop started
// later from a shell passes false so the first window asks for its own shell.
let booting = true;

export fn new_window(x: size, y: size) void = open_window(x, y, 80, 22);

fn open_window(x: size, y: size, cols: size, rows: size) void = {
	let wi = NONE;
	for (let i = 0z; i < MAXWIN; i += 1) {
		if (!wins[i].used) {
			wi = i;
			break;
		};
	};
	if (wi == NONE) {
		return;
	};
	wins[wi].used = true;
	wins[wi].hidden = false;
	wins[wi].cols = cols;
	wins[wi].rows = rows;
	wins[wi].owner = NONE;
	layout(wi);
	const nx = clamp(x: int, (fb::width() - wins[wi].ww): int);
	const ny = clamp(y: int, (fb::height() - wins[wi].wh): int);
	wins[wi].wx = nx: size;
	wins[wi].wy = ny: size;
	wins[wi].total = 1;
	wins[wi].top = 0;
	wins[wi].crow = 0;
	wins[wi].ccol = 0;
	wins[wi].esc = 0;
	blank(wi);
	set_current(wi);
	retile();
	fresh = true;
	if (!booting) {
		match (new_win_hook) {
		case null => void;
		case let f: *fn(wi: size) size =>
			wins[wi].owner = f(wi);
		};
	};
};

fn delete_window(wi: size) void = {
	if (wi == NONE || !wins[wi].used) {
		return;
	};
	damage(drawn(wi));
	wins[wi].graphic = false;
	wins[wi].hidden = false;
	wins[wi].used = false;
	if (gwin == wi) {
		end_grab(false);
	};
	if (sbwin == wi) {
		sbdrag = false;
	};
	let k = 0z;
	for (let i = 0z; i < nz; i += 1) {
		if (zlist[i] != wi) {
			zlist[k] = zlist[i];
			k += 1;
		};
	};
	nz = k;
	if (focus == wi) {
		focus = NONE;
		give_focus(top_visible());
	};
	retile();
};

fn give_focus(wi: size) void = {
	if (wi != NONE) {
		set_current(wi);
	};
};

fn hide_window(wi: size) void = {
	if (wi == NONE) {
		return;
	};
	damage(drawn(wi));
	wins[wi].hidden = !wins[wi].hidden;
	if (!wins[wi].hidden) {
		set_current(wi);
	} else if (focus == wi) {
		focus = NONE;
		give_focus(top_visible());
	};
	retile();
};

fn top_visible() size = {
	let i = nz;
	for (i > 0) {
		i -= 1;
		const wi = zlist[i];
		if (wins[wi].used && !wins[wi].hidden) {
			return wi;
		};
	};
	return NONE;
};

fn scroll_buffer(wi: size) void = {
	const b = base(wi);
	for (let i = 0z; i < (HIST - 1) * MAXCOLS; i += 1) {
		bufs[b + i] = bufs[b + i + MAXCOLS];
	};
	for (let c = 0z; c < MAXCOLS; c += 1) {
		bufs[b + (HIST - 1) * MAXCOLS + c] = (' ': u8);
	};
	wins[wi].crow = HIST - 1;
	if (wins[wi].top > 0) {
		wins[wi].top -= 1;
	};
};

fn follow(wi: size) void = {
	if (wins[wi].crow >= wins[wi].top
			&& wins[wi].crow < wins[wi].top + wins[wi].rows) {
		return;
	};
	if (wins[wi].crow >= wins[wi].rows) {
		wins[wi].top = wins[wi].crow - wins[wi].rows + 1;
	} else {
		wins[wi].top = 0;
	};
	if (wins[wi].top + wins[wi].rows > HIST) {
		wins[wi].top = HIST - wins[wi].rows;
	};
};

fn scroll_to(wi: size, y: size) void = {
	if (wins[wi].total <= wins[wi].rows) {
		return;
	};
	const sh = wins[wi].rows * fb::CH;
	let th = sh * wins[wi].rows / wins[wi].total;
	if (th < 20) {
		th = 20;
	};
	if (th > sh) {
		th = sh;
	};
	const span = sh - th;
	if (span == 0) {
		return;
	};
	let rel: size = if (y > sby(wi)) y - sby(wi) else 0;
	if (rel < th / 2z) {
		rel = th / 2z;
	};
	if (rel > span + th / 2z) {
		rel = span + th / 2z;
	};
	wins[wi].top = (rel - th / 2z) * (wins[wi].total - wins[wi].rows) / span;
	mark_all(wi);
};

fn on_scrollbar(wi: size, x: size, y: size) bool = {
	if (wins[wi].graphic) {
		return false;
	};
	return x >= sbx(wi) && x < sbx(wi) + SB
		&& y >= sby(wi) && y < sby(wi) + wins[wi].rows * fb::CH;
};

fn begin_grab(kind: u8, wi: size, pick: bool) void = {
	grab = kind;
	gwin = wi;
	picked = pick;
	loose = false;
	moved = false;
	grx = mx;
	gry = my;
};

fn begin_move(wi: size, pick: bool) void = {
	begin_grab(1, wi, pick);
	gox = mx - wins[wi].wx;
	goy = my - wins[wi].wy;
};

fn begin_resize(wi: size, e: u8, pick: bool) void = {
	begin_grab(2, wi, pick);
	gedge = e;
	gat = drawn(wi);
	band = gat;
	damage_outline(&band, 2);
};

fn begin_sweep() void = {
	begin_grab(3, NONE, false);
	band = rect { x = mx, y = my, w = 2, h = 2 };
};

fn end_grab(keep: bool) void = {
	const was = grab;
	grab = 0;
	if (was < 2) {
		return;
	};
	damage_outline(&band, 2);
	if (!keep) {
		return;
	};
	if (was == 2) {
		take_size(gwin);
		return;
	};
	const small = fitted(band.w, band.h, false);
	if (small.w > band.w || small.h > band.h) {
		new_window(grx, gry);
		return;
	};
	open_window(band.x, band.y, (small.w - 2 * bord - SB) / fb::CW,
		(small.h - 2 * bord) / fb::CH);
};

fn move_drag() void = {
	const w = &wins[gwin];
	const was = drawn(gwin);
	w.wx = clamp(mx: int - gox: int, fb::width(): int - w.ww: int): size;
	w.wy = clamp(my: int - goy: int, fb::height(): int - w.wh: int): size;
	if (w.wx != was.x || w.wy != was.y) {
		damage(was);
		damage(drawn(gwin));
	};
};

fn fitted(w: size, h: size, graphic: bool) rect = {
	const fw = 2 * bord + (if (graphic) 0z else SB);
	const fh = 2 * bord + head;
	const iw = if (w > fw) w - fw else 0z;
	const ih = if (h > fh) h - fh else 0z;
	if (graphic) {
		return rect {
			w = fw + (if (iw > 64) iw else 64z),
			h = fh + (if (ih > 48) ih else 48z),
			...
		};
	};
	return rect {
		w = fw + clampv((iw / fb::CW): int, MINCOLS: int,
			MAXCOLS: int): size * fb::CW,
		h = fh + clampv((ih / fb::CH): int, MINROWS: int,
			MAXROWS: int): size * fb::CH,
		...
	};
};

fn resize_drag() void = {
	const x1 = (gat.x + gat.w): int;
	const y1 = (gat.y + gat.h): int;
	const dx = mx: int - grx: int;
	const dy = my: int - gry: int;
	let w = gat.w: int;
	let h = gat.h: int;
	if ((gedge & 1) != 0) {
		w = x1 - clamp(gat.x: int + dx, x1);
	} else if ((gedge & 2) != 0) {
		w = clamp(w + dx, fb::width(): int - gat.x: int);
	};
	if ((gedge & 4) != 0) {
		h = y1 - clamp(gat.y: int + dy, y1);
	} else if ((gedge & 8) != 0) {
		h = clamp(h + dy, fb::height(): int - gat.y: int);
	};
	let to = fitted(w: size, h: size, wins[gwin].graphic);
	to.x = if ((gedge & 1) != 0) clamp(x1 - to.w: int, x1): size else gat.x;
	to.y = if ((gedge & 4) != 0) clamp(y1 - to.h: int, y1): size else gat.y;
	set_band(to);
};

fn set_band(to: rect) void = {
	if (to.x == band.x && to.y == band.y && to.w == band.w
			&& to.h == band.h) {
		return;
	};
	damage_outline(&band, 2);
	band = to;
	damage_outline(&band, 2);
};

fn sweep_drag() void = {
	const x = if (mx < grx) mx else grx;
	const y = if (my < gry) my else gry;
	const x1 = if (mx < grx) grx else mx;
	const y1 = if (my < gry) gry else my;
	set_band(rect { x = x, y = y, w = x1 - x + 2, h = y1 - y + 2 });
};

fn take_size(wi: size) void = {
	const was = drawn(wi);
	if (was.w == band.w && was.h == band.h) {
		return;
	};
	const iw = band.w - 2 * bord;
	const ih = band.h - 2 * bord - head;
	if (!wins[wi].graphic) {
		apply_size(wi, (iw - SB) / fb::CW, ih / fb::CH, band.x, band.y);
	} else if (galloc(wi, iw, ih)) {
		glayout(wi);
		wins[wi].wx = band.x;
		wins[wi].wy = band.y;
	};
	damage(was);
	damage(drawn(wi));
};

fn apply_size(wi: size, nc: size, nr: size, nwx: size, nwy: size) void = {
	wins[wi].cols = nc;
	wins[wi].rows = nr;
	layout(wi);
	wins[wi].wx = nwx;
	wins[wi].wy = nwy;
	// The view was at most (total - rows) lines down, but rows just changed.
	// A taller window makes that bound smaller than where the view still
	// sits, and the scrollbar would then place its thumb past the end of
	// the track, outside the window. Pull the view back inside the buffer
	// before anything is drawn.
	if (wins[wi].total > wins[wi].rows) {
		if (wins[wi].top > wins[wi].total - wins[wi].rows) {
			wins[wi].top = wins[wi].total - wins[wi].rows;
		};
	} else {
		wins[wi].top = 0;
	};
	if (wins[wi].top + wins[wi].rows > HIST) {
		wins[wi].top = if (HIST > wins[wi].rows) HIST - wins[wi].rows else 0;
	};
	if (wins[wi].crow >= HIST) {
		wins[wi].crow = HIST - 1;
	};
};

fn open_menu() void = {
	menu_x = clamp(mx: int, fb::width(): int - menu_w(): int): size;
	menu_y = clamp(my: int, fb::height(): int - menu_h(): int): size;
	menu_open = true;
	menu_ready = false;
	menu_sel = -1;
	grx = mx;
	gry = my;
	damage(menu_rect());
};

fn close_menu() void = {
	damage(menu_rect());
	menu_open = false;
};

fn far(a: size, b: size) bool = a > b + 4 || b > a + 4;

fn menu_step(down: u8, up: u8) void = {
	if (down != 0 || far(mx, grx) || far(my, gry)) {
		menu_ready = true;
	};
	const sel = if (menu_ready) menu_hit(mx, my) else -1;
	if (sel != menu_sel) {
		menu_sel = sel;
		damage(menu_rect());
	};
	if (down != 0 && sel < 0) {
		close_menu();
	} else if (up != 0 && menu_ready) {
		close_menu();
		if (sel >= 0) {
			choose(sel: size);
		};
	};
};

fn choose(i: size) void = {
	if (i >= MI) {
		hide_window(hidden_at(i - MI));
		return;
	};
	const a = (i + 1): act;
	if (a == act::EXIT) {
		match (exit_hook) {
		case null =>
			rt::haltsys();
		case let f: *fn() never =>
			f();
		};
	} else if (!tiling) {
		picking = a;
	} else if (a == act::NEW) {
		new_window(mx, my);
	} else {
		act_on(a, find_at(menu_x, menu_y));
	};
};

fn act_on(a: act, wi: size) void = {
	if (wi == NONE) {
		return;
	};
	switch (a) {
	case act::DELETE =>
		close_window(wi);
	case act::HIDE =>
		hide_window(wi);
	case act::MOVE =>
		set_current(wi);
		begin_move(wi, true);
	case act::RESIZE =>
		set_current(wi);
		const w = &wins[wi];
		begin_resize(wi, (if (mx < w.wx + w.ww / 2) 1u8 else 2u8)
			| (if (my < w.wy + w.wh / 2) 4u8 else 8u8), true);
	case => void;
	};
};

fn grab_step(down: u8, btn: u8) void = {
	if (mx != grx || my != gry) {
		moved = true;
	};
	switch (grab) {
	case 1 =>
		move_drag();
	case 2 =>
		resize_drag();
	case =>
		sweep_drag();
	};
	if (loose) {
		if (down != 0) {
			end_grab(true);
		};
	} else if (btn == 0) {
		if (picked && !moved) {
			loose = true;
		} else {
			end_grab(true);
		};
	};
};

fn press(down: u8) void = {
	const wi = find_at(mx, my);
	if (wi == NONE) {
		if ((down & 2) != 0) {
			open_menu();
		};
		return;
	};
	set_current(wi);
	const e = edge_of(wi, mx, my);
	if (e != 0) {
		if ((down & 2) != 0) {
			begin_move(wi, false);
		} else {
			begin_resize(wi, e, false);
		};
	} else if ((down & 1) != 0 && on_scrollbar(wi, mx, my)) {
		sbdrag = true;
		sbwin = wi;
		scroll_to(wi, my);
	};
};

fn wanted_shape() size = {
	if (picking != act::NONE) {
		return picking: size;
	};
	switch (grab) {
	case 1 =>
		return MOVE;
	case 2 =>
		return SIZE;
	case 3 =>
		return CROSS;
	case => void;
	};
	if (menu_open || sbdrag || tiling) {
		return ARROW;
	};
	const wi = find_at(mx, my);
	return if (wi != NONE && edge_of(wi, mx, my) != 0) SIZE else ARROW;
};

// Where a mouse event belongs: the drawing program when the pointer is on its
// picture and no gesture of the desktop's is in the way, the desktop in every
// other case. The motion in the answer is what the program should see, and
// that is none of it when the pointer has wandered off the picture with a
// button still down - a program that turns with the mouse must not turn
// because the pointer was crossing a title bar.
export type route = struct {
	app: bool,
	dx: int,
	dy: int,
};

// Consumes the mouse deltas and button state, and says who they were for.
export fn mouse(dx: int, dy: int, btn: u8) route = {
	if (!on) {
		// There is no desktop to give the event to, so whoever is drawing at
		// the screen is the only one who can want it.
		return route { app = true, dx = dx, dy = dy };
	};
	if ((btn & WHEEL) != 0) {
		return route { app = wheel(btn), dx = 0, dy = 0 };
	};
	const was = pointer_rect();
	mx = clamp(mx: int + dx, fb::width(): int - 1): size;
	my = clamp(my: int + dy, fb::height(): int - 1): size;
	const down = btn & ~lastbtn;
	const up = lastbtn & ~btn;
	const app = if (tiling) tile_mouse(down, up)
		else float_mouse(btn, down, up);
	lastbtn = btn;
	const old = shape;
	shape = wanted_shape();
	const now = pointer_rect();
	if (shape != old || now.x != was.x || now.y != was.y) {
		damage(was);
		damage(now);
	};
	return route { app = app, dx = dx, dy = dy };
};

def WHEEL: u8 = 0x18;
def NOTCH: size = 3;

fn wheel(btn: u8) bool = {
	const wi = find_at(mx, my);
	if (wi == NONE || menu_open || grab != 0) {
		return false;
	};
	const w = &wins[wi];
	if (w.graphic) {
		return wi == focus;
	};
	const last = if (w.total > w.rows) w.total - w.rows else 0z;
	if ((btn & 0x08) != 0) {
		w.top = if (w.top > NOTCH) w.top - NOTCH else 0;
	} else {
		w.top = if (w.top + NOTCH < last) w.top + NOTCH else last;
	};
	mark_all(wi);
	return false;
};

fn tile_mouse(down: u8, up: u8) bool = {
	if (menu_open) {
		menu_step(down, up);
	} else if ((down & 6) != 0) {
		open_menu();
	} else if ((down & 1) != 0) {
		const wi = find_at(mx, my);
		if (wi != NONE && !wins[wi].hidden) {
			set_current(wi);
			retile();
		};
	};
	grab = 0;
	return false;
};

fn float_mouse(btn: u8, down: u8, up: u8) bool = {
	const idle = !menu_open && picking == act::NONE && grab == 0 && !sbdrag;
	const here = idle && (ownbtn & btn) == 0 && is_graphic(focus)
		&& find_at(mx, my) == focus && edge_of(focus, mx, my) == 0;
	const app = here || (idle && appbtn != 0);
	appbtn = if (here) btn else appbtn & btn;
	if (app) {
		return true;
	};
	ownbtn = (ownbtn | down) & btn;
	if (menu_open) {
		menu_step(down, up);
	} else if (picking != act::NONE) {
		if (down != 0) {
			const a = picking;
			picking = act::NONE;
			if (a == act::NEW) {
				begin_sweep();
			} else {
				act_on(a, find_at(mx, my));
			};
		};
	} else if (grab != 0) {
		grab_step(down, btn);
	} else if (sbdrag) {
		if (btn == 0) {
			sbdrag = false;
		} else {
			scroll_to(sbwin, my);
		};
	} else if (down != 0) {
		press(down);
	};
	return false;
};

fn csi_number(final: u8) void = {
	const wi = out_target();
	if (wi == NONE || !wins[wi].used) {
		return;
	};
	let a = 0z;
	let b = 0z;
	let seen = 0;
	for (let i = 0z; i < wins[wi].nparam; i += 1) {
		const c = wins[wi].param[i];
		if (c == (';': u8)) {
			seen += 1;
			continue;
		};
		if (seen == 0) {
			a = a * 10 + (c - ('0': u8));
		} else {
			b = b * 10 + (c - ('0': u8));
		};
	};
	if (final == ('H': u8) || final == ('f': u8)) {
		// Cursor position, counted from one, and a missing number means one.
		let r: size = if (a > 0) a - 1 else 0;
		let c: size = if (b > 0) b - 1 else 0;
		if (r >= HIST) {
			r = HIST - 1;
		};
		if (c >= wins[wi].cols) {
			c = wins[wi].cols - 1;
		};
		wins[wi].crow = r;
		wins[wi].ccol = c;
		if (wins[wi].crow + 1 > wins[wi].total) {
			wins[wi].total = wins[wi].crow + 1;
		};
		follow(wi);
	} else if (final == ('J': u8)) {
		if (a == 2) {
			clear_window(wi);
		} else {
			erase_display(wi, wins[wi].crow, wins[wi].ccol);
		};
	} else if (final == ('K': u8)) {
		erase_display(wi, wins[wi].crow, wins[wi].ccol);
	} else if (final == ('A': u8)) {
		if (wins[wi].crow > 0) {
			wins[wi].crow -= 1;
		};
	} else if (final == ('B': u8)) {
		if (wins[wi].crow + 1 < HIST) {
			wins[wi].crow += 1;
		};
	} else if (final == ('C': u8)) {
		if (wins[wi].ccol + 1 < wins[wi].cols) {
			wins[wi].ccol += 1;
		};
	} else if (final == ('D': u8)) {
		if (wins[wi].ccol > 0) {
			wins[wi].ccol -= 1;
		};
	};
};

// Blanks a run of the window's text buffer.
fn erase_range(wi: size, from: size, to: size) void = {
	if (to > HIST * MAXCOLS) {
		to = HIST * MAXCOLS;
	};
	for (let i = from; i < to; i += 1) {
		bufs[i] = (' ': u8);
	};
};

// Blanks from a position to the end of that line.
fn erase_display(wi: size, li: size, col: size) void = {
	if (li >= HIST) {
		return;
	};
	erase_range(wi, at(wi, li, col), at(wi, li, wins[wi].cols));
};

fn clear_window(wi: size) void = {
	blank(wi);
	wins[wi].crow = 0;
	wins[wi].ccol = 0;
	wins[wi].top = 0;
	wins[wi].total = 1;
};

export fn putc(ch: u8) void = {
	if (!on) {
		return;
	};
	const wi = out_target();
	if (wi == NONE || !wins[wi].used) {
		return;
	};
	if (wins[wi].esc == 1) {
		wins[wi].esc = 0;
		if (ch == ('[': u8)) {
			wins[wi].esc = 2;
			wins[wi].nparam = 0;
		};
		return;
	};
	if (wins[wi].esc == 2) {
		if ((ch >= ('0': u8) && ch <= ('9': u8)) || ch == (';': u8)) {
			if (wins[wi].nparam < len(wins[wi].param)) {
				wins[wi].param[wins[wi].nparam] = ch;
				wins[wi].nparam += 1;
			};
			return;
		};
		wins[wi].esc = 0;
		const top = wins[wi].top;
		mark(wi, wins[wi].crow);
		csi_number(ch);
		mark(wi, wins[wi].crow);
		if (ch == 'J' || wins[wi].top != top) {
			mark_all(wi);
		};
		return;
	};
	if (ch == 0x1B) {
		wins[wi].esc = 1;
		return;
	};
	const top = wins[wi].top;
	const total = wins[wi].total;
	mark(wi, wins[wi].crow);
	if (ch == ('\n': u8)) {
		wins[wi].crow += 1;
		wins[wi].ccol = 0;
		if (wins[wi].crow >= HIST) {
			scroll_buffer(wi);
		};
	} else if (ch == ('\r': u8)) {
		wins[wi].ccol = 0;
	} else if (ch == ('\b': u8)) {
		if (wins[wi].ccol > 0) {
			wins[wi].ccol -= 1;
		} else if (wins[wi].crow > 0) {
			wins[wi].crow -= 1;
			wins[wi].ccol = wins[wi].cols - 1;
		};
	} else {
		bufs[at(wi, wins[wi].crow, wins[wi].ccol)] = ch;
		wins[wi].ccol += 1;
		if (wins[wi].ccol >= wins[wi].cols) {
			wins[wi].ccol = 0;
			wins[wi].crow += 1;
			if (wins[wi].crow >= HIST) {
				scroll_buffer(wi);
			};
		};
	};
	if (wins[wi].crow + 1 > wins[wi].total) {
		wins[wi].total = wins[wi].crow + 1;
		if (wins[wi].total > HIST) {
			wins[wi].total = HIST;
		};
	};
	follow(wi);
	mark(wi, wins[wi].crow);
	if (wins[wi].top != top || wins[wi].total != total
			|| wins[wi].crow == HIST - 1) {
		mark_all(wi);
	};
};

export fn begin(kernel_shell: bool) void = {
	if (!fb::active()) {
		return;
	};
	const off: [1]u8 = [0];
	_ = rt::writefile("/dev/fbconsole", off[..]);
	on = true;
	nz = 0;
	focus = NONE;
	grab = 0;
	menu_open = false;
	sbdrag = false;
	for (let i = 0z; i < MAXWIN; i += 1) {
		wins[i].graphic = false;
		wins[i].used = false;
		wins[i].lo = HIST;
	};
	appbtn = 0;

	const ww = 80 * fb::CW + 2 * bord + SB;
	const wh = head + 2 * bord + 22 * fb::CH;
	mx = fb::width() / 2;
	my = fb::height() / 2;
	booting = kernel_shell;
	new_window((fb::width() - ww) / 2, (fb::height() - wh) / 2);
	booting = false;
	fresh = false;		// the shell prints the first prompt itself
	damage_all();
};
