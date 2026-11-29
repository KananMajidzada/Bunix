use lib;
use rt;

// Theme files are plain text and live under /usr, which every namespace can
// see. The WM owns the colors: the kernel console and panic screen keep their
// fixed defaults because they draw before any file can be read.

def PATH: str = "/usr/etc/theme";
def RELOAD: str = "/usr/etc/theme.reload";

const DEFAULT: str = "# Bunix theme\ndesktop=0xC9C9C9\nwindow_bg=0xFFFFFF\nterm_fg=0x000000\ncursor_fg=0xFFFFFF\ncursor_bg=0x000000\ntitle_bg=0x3B3B3B\ntitle_active_fg=0xFFFFFF\ntitle_inactive_fg=0xB0B0B0\nborder_active=0x000000\nborder_inactive=0x5A5A5A\nmenu_bg=0xFFFFFF\nmenu_fg=0x000000\nmenu_selected_bg=0x3B3B3B\nmenu_selected_fg=0xFFFFFF\nmenu_border=0x000000\npointer_edge=0xFFFFFF\npointer_fill=0x000000\ntrack=0xDCDCDC\nthumb=0x8C8C8C\n";

let curbuf: [4096]u8 = [0...];
let lastbuf: [4096]u8 = [0...];
let lastlen: size = 0;

fn hex(c: u8) u64 = {
	if (c >= ('0': u8) && c <= ('9': u8)) {
		return (c - ('0': u8)): u64;
	};
	if (c >= ('a': u8) && c <= ('f': u8)) {
		return (c - ('a': u8)): u64 + 10;
	};
	if (c >= ('A': u8) && c <= ('F': u8)) {
		return (c - ('A': u8)): u64 + 10;
	};
	return 16;
};

fn color(s: []u8, out: *u32) bool = {
	let i = 0z;
	if (len(s) >= 2 && s[0] == ('0': u8) &&
			(s[1] == ('x': u8) || s[1] == ('X': u8))) {
		i = 2;
	} else if (len(s) >= 1 && s[0] == ('#': u8)) {
		i = 1;
	};
	if (len(s) - i != 6) {
		return false;
	};
	let v = 0u64;
	for (let j = 0z; j < 6; j += 1) {
		const d = hex(s[i + j]);
		if (d >= 16) {
			return false;
		};
		v = v * 16 + d;
	};
	*out = v: u32;
	return true;
};

fn eqstr(b: []u8, s: str) bool = return lib::str_eq(b, *(&s: *[]u8));

fn trim(b: []u8) []u8 = {
	let a = 0z;
	let z = len(b);
	for (a < z && (b[a] == (' ': u8) || b[a] == ('\t': u8) ||
			b[a] == ('\r': u8))) {
		a += 1;
	};
	for (z > a && (b[z - 1] == (' ': u8) || b[z - 1] == ('\t': u8) ||
			b[z - 1] == ('\r': u8))) {
		z -= 1;
	};
	return b[a..z];
};

// Colors are only written back when a parsed value really differs. Rewriting
// the file with the same colors, or with only comments and bad keys, therefore
// costs one read and no repaint.
fn apply(field: *u32, value: u32, changed: *bool) void = {
	if (*field != value) {
		*field = value;
		*changed = true;
	};
};

fn parse(b: []u8) bool = {
	let desktop = DESKTOP;
	let window_bg = WINDOW_BG;
	let termfg = TERMFG;
	let cursorfg = CURSORFG;
	let cursor_bg = CURSORBG;
	let title_bg = TITLEBG;
	let title_fg = TITLEFG;
	let title_idle = TITLEIDLE;
	let border_active = FRAMEHI;
	let border_inactive = FRAME;
	let menu_bg = MENUBG;
	let menu_fg = MENUFG;
	let menu_sel = MENUSEL;
	let menu_sel_fg = MENUSELFG;
	let menu_border = MENUBORDER;
	let ptr_edge = PTREDGE;
	let ptr_fill = PTRFILL;
	let track = TRACK;
	let thumb = THUMB;

	let start = 0z;
	for (let i = 0z; i <= len(b); i += 1) {
		if (i != len(b) && b[i] != ('\n': u8)) {
			continue;
		};
		const line = trim(b[start..i]);
		start = i + 1;
		if (len(line) == 0 || line[0] == ('#': u8)) {
			continue;
		};
		let eq = len(line);
		for (let j = 0z; j < len(line); j += 1) {
			if (line[j] == ('=': u8)) {
				eq = j;
				break;
			};
		};
		if (eq == len(line)) {
			continue;
		};
		const key = trim(line[..eq]);
		const val = trim(line[eq + 1..]);
		let c = 0u32;
		if (!color(val, &c)) {
			continue;
		};
		if (eqstr(key, "desktop")) {
			desktop = c;
		} else if (eqstr(key, "window_bg")) {
			window_bg = c;
		} else if (eqstr(key, "term_fg")) {
			termfg = c;
		} else if (eqstr(key, "cursor_fg")) {
			cursorfg = c;
		} else if (eqstr(key, "cursor_bg")) {
			cursor_bg = c;
		} else if (eqstr(key, "title_bg")) {
			title_bg = c;
		} else if (eqstr(key, "title_active_fg")) {
			title_fg = c;
		} else if (eqstr(key, "title_inactive_fg")) {
			title_idle = c;
		} else if (eqstr(key, "border_active")) {
			border_active = c;
		} else if (eqstr(key, "border_inactive")) {
			border_inactive = c;
		} else if (eqstr(key, "menu_bg")) {
			menu_bg = c;
		} else if (eqstr(key, "menu_fg")) {
			menu_fg = c;
		} else if (eqstr(key, "menu_selected_bg")) {
			menu_sel = c;
		} else if (eqstr(key, "menu_selected_fg")) {
			menu_sel_fg = c;
		} else if (eqstr(key, "menu_border")) {
			menu_border = c;
		} else if (eqstr(key, "pointer_edge")) {
			ptr_edge = c;
		} else if (eqstr(key, "pointer_fill")) {
			ptr_fill = c;
		} else if (eqstr(key, "track")) {
			track = c;
		} else if (eqstr(key, "thumb")) {
			thumb = c;
		};
	};

	let changed = false;
	apply(&DESKTOP, desktop, &changed);
	apply(&WINDOW_BG, window_bg, &changed);
	apply(&TERMFG, termfg, &changed);
	apply(&CURSORFG, cursorfg, &changed);
	apply(&CURSORBG, cursor_bg, &changed);
	apply(&TITLEBG, title_bg, &changed);
	apply(&TITLEFG, title_fg, &changed);
	apply(&TITLEIDLE, title_idle, &changed);
	apply(&FRAMEHI, border_active, &changed);
	apply(&FRAME, border_inactive, &changed);
	apply(&MENUBG, menu_bg, &changed);
	apply(&MENUFG, menu_fg, &changed);
	apply(&MENUSEL, menu_sel, &changed);
	apply(&MENUSELFG, menu_sel_fg, &changed);
	apply(&MENUBORDER, menu_border, &changed);
	apply(&PTREDGE, ptr_edge, &changed);
	apply(&PTRFILL, ptr_fill, &changed);
	apply(&TRACK, track, &changed);
	apply(&THUMB, thumb, &changed);
	return changed;
};

// Called on every WM loop. The file is small, so comparing it is cheaper than
// worrying about a watch service. The reload marker lets `theme reload` force
// a fresh read even when the file bytes did not change; a repaint only happens
// if that read actually changed a color.
export fn poll() void = {
	const force = rt::exists(RELOAD);
	const n = rt::readfile(PATH, curbuf[..]);
	let same = n == lastlen;
	if (same) {
		for (let i = 0z; i < n; i += 1) {
			if (curbuf[i] != lastbuf[i]) {
				same = false;
				break;
			};
		};
	};
	if (!force && same) {
		return;
	};
	if (force) {
		_ = rt::remove(RELOAD);
	};
	for (let i = 0z; i < n; i += 1) {
		lastbuf[i] = curbuf[i];
	};
	lastlen = n;
	if (parse(curbuf[..n])) {
		repaint();
	};
};

export fn load() void = {
	if (!rt::exists(PATH)) {
		_ = rt::mkdir("/usr/etc");
		_ = rt::writefile(PATH, *(&DEFAULT: *[]u8));
	};
	poll();
};
