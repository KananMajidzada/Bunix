// mei - small terminal editor.
// Whole file in memory. Save is tmp+readback+replace; too-large files open read-only.

use lib;
use rt;

def MAXLINES: size = 512;
def MAXCOLS: size = 200;
// Whole-file limit: three buffers must hold every line plus its newline.
def MAXFILE: size = MAXLINES * (MAXCOLS + 1) + 1;
def TABSTOP: size = 4;

def KEY_UP: u8 = 0xE1;
def KEY_DOWN: u8 = 0xE2;
def KEY_RIGHT: u8 = 0xE3;
def KEY_LEFT: u8 = 0xE4;
def KEY_HOME: u8 = 0xE5;
def KEY_END: u8 = 0xE6;
def KEY_INS: u8 = 0xE7;
def KEY_CTRL_HOME: u8 = 0xF3;
def KEY_CTRL_END: u8 = 0xF4;

let ROWS: size = 20;
let SCRCOLS: size = 78;

let lines: [MAXLINES][MAXCOLS]u8 = [[0...]...];
let llens: [MAXLINES]size = [0...];
let nlines: size = 1;
let outbuf: [MAXFILE]u8 = [0...];
let checkbuf: [MAXFILE]u8 = [0...];
let origbuf: [MAXFILE]u8 = [0...];
let origlen = 0z;
let pathbuf: [256]u8 = [0...];
let tmpbuf: [272]u8 = [0...];
let plen: size = 0;
let dirty = false;
let readonly = false;
let existed = false;
let ends_nl = false;
let quit_armed = false;
let msgbuf: [120]u8 = [0...];
let msglen: size = 0;
let msgset = false;

let curline: size = 0;
let curcol: size = 0;
let leftcol: size = 0;
let wantcol: size = ~0z;
let top: size = 0;

fn path() str = {
	return *(&pathbuf[..plen]: *str);
};

fn say(s: str) void = {
	const b = *(&s: *[]u8);
	let n = len(b);
	if (n > len(msgbuf)) {
		n = len(msgbuf);
	};
	for (let i = 0z; i < n; i += 1) {
		msgbuf[i] = b[i];
	};
	msglen = n;
	msgset = true;
};

fn add(s: str) void = {
	const b = *(&s: *[]u8);
	for (let i = 0z; i < len(b) && msglen < len(msgbuf); i += 1) {
		msgbuf[msglen] = b[i];
		msglen += 1;
	};
	msgset = true;
};

fn saynum(prefix: str, v: size) void = {
	say(prefix);
	append_num(msgbuf[..], &msglen, v);
};

fn esc(s: str) void = {
	rt::write(*(&s: *[]u8));
};

fn at(row: size, col: size) void = {
	let buf: [16]u8 = [0...];
	buf[0] = 0x1B;
	buf[1] = 0x5B;
	let i = 2z;
	put_num(buf[..], &i, row + 1);
	buf[i] = (';': u8);
	i += 1;
	put_num(buf[..], &i, col + 1);
	buf[i] = ('H': u8);
	i += 1;
	rt::write(buf[..i]);
};

fn put_num(buf: []u8, at: *size, v: size) void = {
	let tmp: [20]u8 = [0...];
	let k = len(tmp);
	if (v == 0) {
		k -= 1;
		tmp[k] = ('0': u8);
	} else {
		let n = v;
		for (n > 0) {
			k -= 1;
			tmp[k] = ((n % 10): u8) + ('0': u8);
			n /= 10;
		};
	};
	for (let j = k; j < len(tmp) && *at < len(buf); j += 1) {
		buf[*at] = tmp[j];
		*at = *at + 1;
	};
};

fn clear() void = {
	esc("\x1b[2J\x1b[H");
};

fn clr_line() void = {
	esc("\x1b[K");
};

fn getch() u8 = {
	for (true) {
		const c = rt::readchr();
		if (c == 0) {
			rt::cop();
			continue;
		};
		return c;
	};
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

fn tmp_path() str = {
	const suffix: str = ".mei.tmp";
	const s = *(&suffix: *[]u8);
	if (plen + len(s) >= len(tmpbuf)) {
		return "";
	};
	for (let i = 0z; i < plen; i += 1) {
		tmpbuf[i] = pathbuf[i];
	};
	for (let i = 0z; i < len(s); i += 1) {
		tmpbuf[plen + i] = s[i];
	};
	tmpbuf[plen + len(s)] = 0;
	return *(&tmpbuf[..plen + len(s)]: *str);
};

fn load_over(s: []u8) void = {
	if (len(s) > MAXCOLS || nlines >= MAXLINES) {
		readonly = true;
	};
};

fn load() void = {
	nlines = 0;
	readonly = false;
	existed = rt::exists(path());
	const fsize = if (existed) (rt::filesize(path()): size) else 0z;
	let n = if (existed) rt::readfile(path(), outbuf[..]) else 0z;
	if (n < fsize || n >= len(outbuf)) {
		readonly = true;
	};
	origlen = n;
	for (let i = 0z; i < n; i += 1) {
		origbuf[i] = outbuf[i];
	};
	ends_nl = n > 0 && outbuf[n - 1] == ('\n': u8);

	let start = 0z;
	for (let i = 0z; i <= n; i += 1) {
		if (i == n || outbuf[i] == ('\n': u8)) {
			load_over(outbuf[start..i]);
			add_line(outbuf[start..i]);
			start = i + 1;
		};
	};
	if (nlines == 0) {
		add_line(outbuf[..0]);
	};
	if (ends_nl && nlines > 1) {
		nlines -= 1;
	};
	curline = 0;
	curcol = 0;
	leftcol = 0;
	wantcol = 0;
	top = 0;
	dirty = false;
	quit_armed = false;
	touch_all();
	if (readonly) {
		say("mei: file is too large, opened read-only");
	};
};

fn add_line(s: []u8) void = {
	if (nlines >= MAXLINES) {
		return;
	};
	let k = len(s);
	if (k > MAXCOLS) {
		k = MAXCOLS;
	};
	for (let i = 0z; i < k; i += 1) {
		lines[nlines][i] = s[i];
	};
	llens[nlines] = k;
	nlines += 1;
};

fn move_line(dst: size, src: size) void = {
	llens[dst] = llens[src];
	for (let i = 0z; i < llens[src]; i += 1) {
		lines[dst][i] = lines[src][i];
	};
};

fn clamp_cursor() void = {
	if (curline >= nlines) {
		curline = if (nlines > 0) nlines - 1 else 0;
	};
	if (curcol > llens[curline]) {
		curcol = llens[curline];
	};
};

fn serialize() size = {
	let n = 0z;
	for (let i = 0z; i < nlines; i += 1) {
		for (let j = 0z; j < llens[i]; j += 1) {
			outbuf[n] = lines[i][j];
			n += 1;
		};
		if (i + 1 < nlines || ends_nl) {
			outbuf[n] = '\n';
			n += 1;
		};
	};
	return n;
};

fn write_verified(dest: str, data: []u8) bool = {
	if (rt::writefile(dest, data) != len(data)) {
		return false;
	};
	const n = rt::readfile(dest, checkbuf[..]);
	return n == len(data) && same(checkbuf[..n], data);
};

fn restore_original() void = {
	if (existed) {
		_ = write_verified(path(), origbuf[..origlen]);
	} else {
		_ = rt::remove(path());
	};
};

fn save() bool = {
	if (readonly) {
		say("mei: file is read-only");
		return false;
	};
	const n = serialize();
	const tmp = tmp_path();
	if (len(*(&tmp: *[]u8)) == 0) {
		say("mei: path is too long for a temporary file");
		return false;
	};
	if (!write_verified(tmp, outbuf[..n])) {
		_ = rt::remove(tmp);
		restore_original();
		say("mei: could not verify the saved file");
		return false;
	};
	if (!write_verified(path(), outbuf[..n])) {
		_ = rt::remove(tmp);
		restore_original();
		say("mei: could not write the file");
		return false;
	};
	_ = rt::remove(tmp);
	dirty = false;
	quit_armed = false;
	saynum("mei: wrote ", n);
	add(" bytes");
	return true;
};

fn gutter_of(li: size) void = {
	let num = li + 1;
	let digits = 1;
	if (num >= 1000) {
		digits = 4;
	} else if (num >= 100) {
		digits = 3;
	} else if (num >= 10) {
		digits = 2;
	};
	let buf: [10]u8 = [0...];
	let i = 0z;
	for (let s = digits; s < 4; s += 1) {
		buf[i] = (' ': u8);
		i += 1;
	};
	append_num(buf[..], &i, num);
	buf[i] = ('~': u8);
	i += 1;
	rt::write(buf[..i]);
};

fn gutter_past_end() void = {
	const s: str = "    ~";
	rt::write(*(&s: *[]u8));
};

let dlo: size = 0;
let dhi: size = 0;
let drew_top: size = 0;
let drew_rows: size = 0;
let drew_all = false;

fn touch(r: size) void = {
	if (r >= ROWS) {
		return;
	};
	if (dlo <= dhi) {
		if (r < dlo) {
			dlo = r;
		};
		if (r > dhi) {
			dhi = r;
		};
	} else {
		dlo = r;
		dhi = r;
	};
};

fn touch_all() void = {
	dlo = 0;
	dhi = ROWS - 1;
};

fn draw_row(r: size) void = {
	const li = top + r;
	at(r, 0);
	if (li < nlines) {
		if (r + 1 < ROWS) {
			gutter_of(li);
		} else {
			const pad: str = "     ";
			rt::write(*(&pad: *[]u8));
		};
		const body = lines[li];
		const lt: str = "<";
		const gt: str = ">";
		let off = leftcol;
		let avail = SCRCOLS;
		if (off > 0) {
			rt::write(*(&lt: *[]u8));
			off += 1;
			if (avail > 0) {
				avail -= 1;
			};
		};
		const end = llens[li];
		if (off > end) {
			off = end;
		};
		let show = end - off;
		const more = show > avail;
		if (more) {
			if (avail > 0) {
				show = avail - 1;
			} else {
				show = 0;
			};
		};
		rt::write(body[off..off + show]);
		if (more && avail > 0) {
			rt::write(*(&gt: *[]u8));
		};
	} else if (r + 1 < ROWS) {
		gutter_past_end();
	};
	clr_line();
};

fn draw() void = {
	if (drew_all || top != drew_top || ROWS != drew_rows) {
		clear();
		touch_all();
		drew_all = true;
		drew_top = top;
		drew_rows = ROWS;
	};
	for (let r = dlo; r <= dhi; r += 1) {
		draw_row(r);
	};
	dlo = ROWS;
	dhi = 0;
	at(ROWS, 0);
	if (msgset) {
		rt::write(msgbuf[..msglen]);
		clr_line();
		msgset = false;
	} else {
		const lead: str = "mei ";
		const sep: str = "  ";
		rt::write(*(&lead: *[]u8));
		rt::write(pathbuf[..plen]);
		rt::write(*(&sep: *[]u8));
		let info: [64]u8 = [0...];
		let i = 0z;
		append_str(info[..], &i, "ln ");
		append_num(info[..], &i, curline + 1);
		append_str(info[..], &i, "/");
		append_num(info[..], &i, nlines);
		append_str(info[..], &i, "  col ");
		append_num(info[..], &i, curcol + 1);
		if (readonly) {
			append_str(info[..], &i, "  [read-only]");
		} else if (dirty) {
			append_str(info[..], &i, "  [modified]");
		};
		rt::write(info[..i]);
		clr_line();
	};
	let scol = curcol - leftcol;
	if (scol >= SCRCOLS) {
		scol = if (SCRCOLS > 0) SCRCOLS - 1 else 0;
	};
	at(curline - top, gutter() + scol);
};

fn gutter() size = {
	return 5;
};

fn fit_screen() void = {
	const r = rt::screen_rows();
	const w = rt::screen_cols();
	if (r > 4) {
		ROWS = r: size - 1;
	};
	if (w > 12) {
		SCRCOLS = w: size - gutter();
	};
	if (ROWS > MAXLINES) {
		ROWS = MAXLINES;
	};
};

let fit_rows: size = 0;
let fit_cols: size = 0;

fn refit() void = {
	const r = rt::screen_rows(): size;
	const w = rt::screen_cols(): size;
	if (r == fit_rows && w == fit_cols) {
		return;
	};
	fit_rows = r;
	fit_cols = w;
	fit_screen();
	clamp_cursor();
	scroll_to_cursor();
};

fn append_str(buf: []u8, at: *size, s: str) void = {
	const b = *(&s: *[]u8);
	for (let i = 0z; i < len(b) && *at < len(buf); i += 1) {
		buf[*at] = b[i];
		*at = *at + 1;
	};
};

fn append_num(buf: []u8, at: *size, v: size) void = {
	let tmp: [20]u8 = [0...];
	let k = len(tmp);
	if (v == 0) {
		k -= 1;
		tmp[k] = '0': u8;
	} else {
		let n = v;
		for (n > 0) {
			k -= 1;
			tmp[k] = ((n % 10): u8) + ('0': u8);
			n /= 10;
		};
	};
	for (let j = k; j < len(tmp) && *at < len(buf); j += 1) {
		buf[*at] = tmp[j];
		*at = *at + 1;
	};
};

fn scroll_to_cursor() void = {
	if (curline < top) {
		top = curline;
	};
	if (curline >= top + ROWS - 1) {
		top = curline - (ROWS - 2);
	};
	if (curcol < leftcol) {
		leftcol = curcol;
	};
	if (SCRCOLS > 0 && curcol >= leftcol + SCRCOLS) {
		leftcol = curcol - SCRCOLS + 1;
	};
	touch_all();
};

fn insert_char(c: u8) void = {
	const ln = curline;
	if (llens[ln] >= MAXCOLS) {
		say("mei: line too long");
		return;
	};
	const from = llens[ln];
	for (let i = from; i > curcol; i -= 1) {
		lines[ln][i] = lines[ln][i - 1];
	};
	lines[ln][curcol] = c;
	llens[ln] += 1;
	curcol += 1;
	dirty = true;
	touch(curline);
};

fn delete_char() void = {
	const ln = curline;
	if (curcol == 0) {
		return;
	};
	const from = curcol - 1;
	for (let i = from; i + 1 < llens[ln]; i += 1) {
		lines[ln][i] = lines[ln][i + 1];
	};
	llens[ln] -= 1;
	curcol -= 1;
	dirty = true;
	touch(curline);
};

fn delete_forward() void = {
	const ln = curline;
	if (curcol >= llens[ln]) {
		return;
	};
	const from = curcol;
	for (let i = from; i + 1 < llens[ln]; i += 1) {
		lines[ln][i] = lines[ln][i + 1];
	};
	llens[ln] -= 1;
	dirty = true;
	touch(curline);
};

fn split_line() void = {
	const ln = curline;
	if (nlines >= MAXLINES) {
		say("mei: too many lines");
		return;
	};
	let j = nlines;
	for (j > ln + 1) {
		move_line(j, j - 1);
		j -= 1;
	};
	const tail = llens[ln] - curcol;
	llens[ln + 1] = tail;
	for (let i = 0z; i < tail; i += 1) {
		lines[ln + 1][i] = lines[ln][curcol + i];
	};
	llens[ln] = curcol;
	nlines += 1;
	curline += 1;
	curcol = 0;
	dirty = true;
	touch(curline - 1);
	touch(curline);
};

fn join_prev() void = {
	if (curline == 0) {
		return;
	};
	const ln = curline;
	let prev = ln - 1;
	if (llens[prev] + llens[ln] > MAXCOLS) {
		say("mei: joined line would be too long");
		return;
	};
	let at = llens[prev];
	for (let i = 0z; i < llens[ln]; i += 1) {
		lines[prev][at + i] = lines[ln][i];
	};
	llens[prev] += llens[ln];
	let j = prev;
	for (j + 1 < nlines) {
		move_line(j, j + 1);
		j += 1;
	};
	nlines -= 1;
	curline = prev;
	curcol = at;
	dirty = true;
	touch(curline);
	touch(curline + 1);
};

fn kill_line() void = {
	if (nlines == 1) {
		llens[0] = 0;
		curcol = 0;
		dirty = true;
		return;
	};
	let j = curline;
	for (j + 1 < nlines) {
		move_line(j, j + 1);
		j += 1;
	};
	nlines -= 1;
	clamp_cursor();
	dirty = true;
	touch_all();
};

fn insert_newline_before() void = {
	if (nlines >= MAXLINES) {
		say("mei: too many lines");
		return;
	};
	let j = nlines;
	for (j > curline) {
		move_line(j, j - 1);
		j -= 1;
	};
	llens[curline] = 0;
	nlines += 1;
	curcol = 0;
	dirty = true;
	touch(curline - 1);
	touch(curline);
};

fn nextbyte(wait: u64) u8 = {
	const deadline = rt::millis() + wait;
	for (true) {
		const c = rt::readchr();
		if (c != 0) {
			return c;
		};
		if (rt::millis() >= deadline) {
			return 0;
		};
		rt::cop();
	};
};

fn param_part(s: []u8, nth: size) []u8 = {
	let part = 0z;
	let start = 0z;
	for (let i = 0z; i <= len(s); i += 1) {
		if (i != len(s) && s[i] != (';': u8)) {
			continue;
		};
		if (part == nth) {
			return s[start..i];
		};
		part += 1;
		start = i + 1;
	};
	return s[..0];
};

fn param_num(s: []u8, nth: size) size = {
	const p = param_part(s, nth);
	let v = 0z;
	for (let i = 0z; i < len(p); i += 1) {
		if (p[i] < ('0': u8) || p[i] > ('9': u8)) {
			break;
		};
		v = v * 10 + ((p[i] - ('0': u8)): size);
	};
	return v;
};

fn key() u8 = {
	const c = getch();
	if (c != 0x1B) {
		return c;
	};
	const intro = nextbyte(120);
	if (intro != ('[': u8) && intro != ('O': u8)) {
		return 0x1B;
	};
	let params: [12]u8 = [0...];
	let nparams = 0z;
	let m = nextbyte(200);
	if (m == 0) {
		return 0x1B;
	};
	for ((m >= ('0': u8) && m <= ('9': u8)) || m == (';': u8)) {
		if (nparams < len(params)) {
			params[nparams] = m;
			nparams += 1;
		};
		m = nextbyte(200);
		if (m == 0) {
			return 0x1B;
		};
	};
	const p = params[..nparams];
	const first = param_num(p, 0);
	const mod = param_num(p, 1);

	if (m == ('A': u8)) {
		return KEY_UP;
	};
	if (m == ('B': u8)) {
		return KEY_DOWN;
	};
	if (m == ('C': u8)) {
		return KEY_RIGHT;
	};
	if (m == ('D': u8)) {
		return KEY_LEFT;
	};
	if (m == ('H': u8) || m == ('F': u8) || first == 1 || first == 7) {
		if (m == ('H': u8) || m == ('F': u8)) {
			return if (m == ('H': u8)) KEY_HOME else KEY_END;
		};
		if (first == 1 || first == 7) {
			return if (mod == 5) KEY_CTRL_HOME else KEY_HOME;
		};
	};
	if (m == ('F': u8) || first == 4 || first == 8) {
		if (first == 4 || first == 8) {
			return if (mod == 5) KEY_CTRL_END else KEY_END;
		};
	};
	if (m == ('~': u8)) {
		if (first == 3) {
			return 0x7F;
		};
		if (first == 2) {
			return KEY_INS;
		};
		if (first == 5) {
			return 0xF1;
		};
		if (first == 6) {
			return 0xF2;
		};
	};
	return 0x1B;
};

fn quit_check() bool = {
	if (!dirty) {
		return true;
	};
	if (quit_armed) {
		return true;
	};
	say("mei: unsaved changes (Ctrl-X saves and quits, Ctrl-Q again discards)");
	quit_armed = true;
	return false;
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	if (len(arg) == 0) {
		rt::println("usage: mei <file>");
		return;
	};
	let k = len(arg);
	if (k > len(pathbuf)) {
		k = len(pathbuf);
	};
	for (let i = 0z; i < k; i += 1) {
		pathbuf[i] = arg[i];
	};
	plen = k;

	refit();
	load();

	if (!readonly) {
		if (nlines == 1 && llens[0] == 0) {
			say("mei: new file. type to write, ^S save, ^Q quit");
		} else {
			say("^S save  ^X save+quit  ^Q quit  arrows move");
		};
	};

	let running = true;
	for (running) {
		refit();
		draw();
		const k = key();
		const vertical = k == KEY_UP || k == KEY_DOWN || k == 0xF1 ||
			k == 0xF2 || k == KEY_CTRL_HOME || k == KEY_CTRL_END;
		if (k == 0x11) {                 // Ctrl-Q
			if (quit_check()) {
				running = false;
			} else {
				draw();
			};
		} else if (k == 0x13) {          // Ctrl-S
			save();
		} else if (k == 0x18) {          // Ctrl-X
			if (save()) {
				running = false;
			};
		} else if (k == 0x0B) {          // Ctrl-K
			kill_line();
		} else if (k == 0x08) {          // Ctrl-H, same as Backspace
			delete_char();
		} else if (k == 0x7F) {          // Delete
			delete_forward();
		} else if (k == 0x1B) {          // Escape clears a warning
			say("");
		} else if (k == '\n' || k == '\r') {
			split_line();
		} else if (k == '\t') {
			for (let i = curcol; i % TABSTOP != 0; i += 1) {
				insert_char((' ': u8));
			};
		} else if (k == KEY_UP) {
			if (curline > 0) {
				curline -= 1;
			};
		} else if (k == KEY_DOWN) {
			if (curline + 1 < nlines) {
				curline += 1;
			};
		} else if (k == KEY_RIGHT) {
			if (curcol < llens[curline]) {
				curcol += 1;
			};
		} else if (k == KEY_LEFT) {
			if (curcol > 0) {
				curcol -= 1;
			};
		} else if (k == KEY_HOME || k == KEY_END) {
			curcol = if (k == KEY_HOME) 0 else llens[curline];
		} else if (k == KEY_INS) {       // Insert
			insert_char((' ': u8));
			delete_forward();
		} else if (k == KEY_CTRL_HOME) {
			curline = 0;
		} else if (k == KEY_CTRL_END) {
			curline = if (nlines > 0) nlines - 1 else 0;
		} else if (k == 0xF1) {          // Page Up
			for (let i = 0z; i < ROWS - 2 && curline > 0; i += 1) {
				curline -= 1;
			};
		} else if (k == 0xF2) {          // Page Down
			for (let i = 0z; i < ROWS - 2 && curline + 1 < nlines; i += 1) {
				curline += 1;
			};
		} else if (k >= 0x20 && k < 0x7F) {
			insert_char(k);
		};
		if (vertical) {
			curcol = if (wantcol > llens[curline]) llens[curline] else wantcol;
		} else {
			wantcol = curcol;
		};
		if (k != 0x11) {
			quit_armed = false;
		};
		clamp_cursor();
		scroll_to_cursor();
	};

	clear();
	rt::print("mei: left ");
	rt::println(path());
};
