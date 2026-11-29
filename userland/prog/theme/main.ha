use lib;
use rt;

// The user side of Bunix themes. Colors live in a small text file under /usr,
// so they can be edited with mei or with this command. The window manager polls
// the same file and a small reload marker, so changes appear on the next frame.

def PATH: str = "/usr/etc/theme";
def RELOAD: str = "/usr/etc/theme.reload";

const KEYS: []str = [
	"desktop", "window_bg", "term_fg", "cursor_fg", "cursor_bg",
	"title_bg", "title_active_fg", "title_inactive_fg",
	"border_active", "border_inactive", "menu_bg", "menu_fg",
	"menu_selected_bg", "menu_selected_fg", "menu_border",
	"pointer_edge", "pointer_fill", "track", "thumb",
];

const DEFAULT: str = "# Bunix theme\ndesktop=0xC9C9C9\nwindow_bg=0xFFFFFF\nterm_fg=0x000000\ncursor_fg=0xFFFFFF\ncursor_bg=0x000000\ntitle_bg=0x3B3B3B\ntitle_active_fg=0xFFFFFF\ntitle_inactive_fg=0xB0B0B0\nborder_active=0x000000\nborder_inactive=0x5A5A5A\nmenu_bg=0xFFFFFF\nmenu_fg=0x000000\nmenu_selected_bg=0x3B3B3B\nmenu_selected_fg=0xFFFFFF\nmenu_border=0x000000\npointer_edge=0xFFFFFF\npointer_fill=0x000000\ntrack=0xDCDCDC\nthumb=0x8C8C8C\n";

let inbuf: [4096]u8 = [0...];
let outbuf: [8192]u8 = [0...];
let outlen = 0z;

fn eqstr(b: []u8, s: str) bool = return lib::str_eq(b, *(&s: *[]u8));

fn known(key: []u8) bool = {
	for (let i = 0z; i < len(KEYS); i += 1) {
		if (eqstr(key, KEYS[i])) {
			return true;
		};
	};
	return false;
};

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

// Accepts 0xRRGGBB and #RRGGBB. The value is only checked here; the WM has its
// own copy of the parser so that a hand-edited file is still safe.
fn valid_color(s: []u8) bool = {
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
	for (let j = 0z; j < 6; j += 1) {
		if (hex(s[i + j]) >= 16) {
			return false;
		};
	};
	return true;
};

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

fn current() []u8 = {
	if (rt::exists(PATH)) {
		const n = rt::readfile(PATH, inbuf[..]);
		return inbuf[..n];
	};
	return *(&DEFAULT: *[]u8);
};

fn reload() void = {
	const one: [1]u8 = [1];
	_ = rt::writefile(RELOAD, one[..]);
};

fn puts(s: str) void = put(*(&s: *[]u8));

fn put(b: []u8) void = {
	for (let i = 0z; i < len(b) && outlen < len(outbuf); i += 1) {
		outbuf[outlen] = b[i];
		outlen += 1;
	};
};

fn finish_write() void = {
	const n = rt::writefile(PATH, outbuf[..outlen]);
	if (n != outlen) {
		rt::println("theme: could not write the config");
		return;
	};
	reload();
	rt::print("theme: wrote ");
	rt::printnum(n);
	rt::println(" bytes; the desktop will refresh");
};

fn set(key: []u8, value: []u8) void = {
	if (!known(key)) {
		rt::print("theme: unknown key: ");
		rt::println(*(&key: *str));
		return;
	};
	if (!valid_color(value)) {
		rt::println("theme: colors look like 0xRRGGBB");
		return;
	};

	outlen = 0;
	const text = current();
	let start = 0z;
	let found = false;
	for (let i = 0z; i <= len(text); i += 1) {
		if (i != len(text) && text[i] != ('\n': u8)) {
			continue;
		};
		const line = text[start..i];
		start = i + 1;
		let eq = len(line);
		for (let j = 0z; j < len(line); j += 1) {
			if (line[j] == ('=': u8)) {
				eq = j;
				break;
			};
		};
		if (eq < len(line) && lib::str_eq(trim(line[..eq]), key)) {
			put(key);
			puts("=");
			put(value);
			puts("\n");
			found = true;
		} else {
			put(line);
			if (i < len(text)) {
				puts("\n");
			};
		};
	};
	if (!found) {
		if (outlen > 0 && outbuf[outlen - 1] != ('\n': u8)) {
			puts("\n");
		};
		put(key);
		puts("=");
		put(value);
		puts("\n");
	};
	finish_write();
};

fn get(key: []u8) void = {
	if (!known(key)) {
		rt::print("theme: unknown key: ");
		rt::println(*(&key: *str));
		return;
	};
	const text = current();
	let start = 0z;
	for (let i = 0z; i <= len(text); i += 1) {
		if (i != len(text) && text[i] != ('\n': u8)) {
			continue;
		};
		const line = text[start..i];
		start = i + 1;
		let eq = len(line);
		for (let j = 0z; j < len(line); j += 1) {
			if (line[j] == ('=': u8)) {
				eq = j;
				break;
			};
		};
		if (eq < len(line) && lib::str_eq(trim(line[..eq]), key)) {
			rt::println(*(&line[eq + 1..]: *str));
			return;
		};
	};
	rt::println("theme: key not set");
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n == 0) {
		rt::print("theme file: ");
		rt::println(PATH);
		rt::write(current());
		return;
	};
	if (eqstr(words[0], "default")) {
		outlen = 0;
		put(*(&DEFAULT: *[]u8));
		finish_write();
		return;
	};
	if (eqstr(words[0], "reload")) {
		reload();
		rt::println("theme: refresh requested");
		return;
	};
	if (eqstr(words[0], "list")) {
		for (let i = 0z; i < len(KEYS); i += 1) {
			rt::println(KEYS[i]);
		};
		return;
	};
	if (eqstr(words[0], "get") && n > 1) {
		get(words[1]);
		return;
	};
	if (eqstr(words[0], "set") && n > 2) {
		set(words[1], words[2]);
		return;
	};
	rt::println("usage: theme [list|get KEY|set KEY 0xRRGGBB|default|reload]");
};
