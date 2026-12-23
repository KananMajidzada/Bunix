use fb;
use html;
use http;
use lib;
use rt;

def TAGY: size = 2;
def URLY: size = 22;
def TOP: size = 44;
def FOOT: size = 20;
def BAR: size = 12;
def LEFT: size = 18;

def TAGBG: u32 = 0xDCDCDC;
def GREY: u32 = 0x8C8C8C;
def LINK: u32 = 0x0000AA;
def ERROR: u32 = 0xAA0000;

type mode = enum { READ, URL, SEARCH };

const commands: [_]str = [
	"Back", "Fwd", "Reload", "New", "Next", "Close", "Search", "Quit",
];

let width: size = 0;
let height: size = 0;
let surface: u64 = 0;
let pixels: uintptr = 0;

let typing: mode = mode::READ;
let entry: [http::MAXURL]u8 = [0...];
let nentry: size = 0;
let untouched: bool = false;

let buttons: u64 = 0;
let hover: size = 0;
let dragging: bool = false;

fn columns() size = {
	const n = (width - LEFT - 4) / fb::CW;
	return if (n > 8) n else 8;
};

fn rows() size = if (height > TOP + FOOT + fb::CH)
	(height - TOP - FOOT) / fb::CH else 1;

fn window(w: *size, h: *size, id: *u64) bool = {
	let buf: [48]u8 = [0...];
	const n = rt::readfile("/dev/win", buf[..]);
	let v: [3]u64 = [0...];
	let at = 0z;
	for (let i = 0z; i < 3; i += 1) {
		at += lib::number(buf[at..n], &v[i]) + 1;
		if (at > n) {
			return false;
		};
	};
	*w = v[0]: size;
	*h = v[1]: size;
	*id = v[2];
	return v[0] > 0 && v[1] > 0 && v[2] > 0;
};

fn flip() void = {
	let b: [8]u8 = [0...];
	b[0] = surface: u8;
	_ = rt::writefile("/dev/flip", b[..]);
};

fn write(x: size, y: size, b: []u8, fg: u32, bg: u32) size = {
	let at = x;
	for (let i = 0z; i < len(b) && at + fb::CW <= width; i += 1) {
		fb::cell(at, y, b[i], fg, bg);
		at += fb::CW;
	};
	return at;
};

fn command_x(want: size) size = {
	let x = 4z;
	for (let i = 0z; i < want; i += 1) {
		x += (len(commands[i]) + 1) * fb::CW;
	};
	return x;
};

fn draw_head(p: *page) void = {
	fb::fill(0, 0, width, TOP - 2, TAGBG);
	fb::fill(0, TOP - 2, width, 1, fb::BLACK);
	for (let i = 0z; i < len(commands); i += 1) {
		write(command_x(i), TAGY, bytes(commands[i]), fb::BLACK, TAGBG);
	};
	const count: [3]u8 = [
		'1' + shown: u8, '/', '0' + npages: u8,
	];
	write(command_x(len(commands)), TAGY, count[..], GREY, TAGBG);

	const label = switch (typing) {
	case mode::SEARCH =>
		yield "Wiby:";
	case =>
		yield "URL:";
	};
	const x = write(4, URLY, bytes(label), fb::BLACK, TAGBG) + 4;
	const room = if (width > x + 2 * fb::CW)
		(width - x) / fb::CW - 1 else 1z;
	let b = p.url[..p.nurl];
	if (typing != mode::READ) {
		b = entry[..nentry];
	};
	if (len(b) > room) {
		b = if (typing == mode::READ) b[..room] else b[len(b) - room..];
	};
	const bg = if (typing == mode::READ) TAGBG else fb::WHITE;
	fb::fill(x, URLY, width - x, fb::CH, bg);
	const all = untouched && typing != mode::READ;
	const end = write(x, URLY, b, if (all) fb::WHITE else fb::BLACK,
		if (all) GREY else bg);
	if (typing != mode::READ) {
		fb::fill(end, URLY, 2, fb::CH, fb::BLACK);
	};
};

fn draw_line(p: *page, n: size, y: size) void = {
	const l = &p.lines[n];
	if (l.pic != 0) {
		draw_pic(p, l, y);
		return;
	};
	const d = &p.doc;
	let s = l.span;
	const from = LEFT + indent_of(&d.spans[s], columns()) * fb::CW;
	if (d.spans[s].style == html::RULE && l.end > l.at) {
		fb::fill(LEFT, y + fb::CH / 2, width - LEFT - 4, 1, GREY);
		return;
	};
	let col = 0z;
	for (let i = l.at; i < l.end; i += 1) {
		for (s + 1 < len(d.spans) && d.spans[s + 1].at <= i) {
			s += 1;
		};
		if (d.text[i] == '\t' && col > 0) {
			col += STOP - col % STOP;
			continue;
		};
		const x = from + col * fb::CW;
		const k = d.spans[s].link;
		const picked = k != 0 && k == p.sel;
		const fg = if (picked) fb::WHITE else if (k != 0) LINK
			else fb::BLACK;
		fb::cell(x, y, d.text[i], fg, if (picked) LINK else fb::WHITE);
		if (k != 0) {
			fb::fill(x, y + fb::CH - 1, fb::CW, 1, fg);
		} else if (d.spans[s].style == html::BOLD) {
			fb::fill(x, y + fb::CH - 2, fb::CW, 2, fg);
		};
		col += 1;
	};
};

fn draw_body(p: *page) void = {
	const n = rows();
	const high = n * fb::CH;
	fb::fill(0, TOP - 1, width, height - TOP - FOOT + 1, fb::WHITE);
	if (len(p.lines) > n) {
		const thumb = high * n / len(p.lines) + 4;
		fb::fill(0, TOP, BAR, high, TAGBG);
		fb::fill(0, TOP + (high - thumb) * p.top / (len(p.lines) - n),
			BAR, thumb, GREY);
	};
	for (let i = 0z; i < n && p.top + i < len(p.lines); i += 1) {
		draw_line(p, p.top + i, TOP + i * fb::CH);
	};
};

fn draw_foot(p: *page) void = {
	const y = height - FOOT;
	fb::fill(0, y, width, FOOT, TAGBG);
	fb::fill(0, y, width, 1, fb::BLACK);
	const k = if (hover != 0) hover else p.sel;
	if (p.nnote > 0) {
		write(4, y + 3, p.note[..p.nnote],
			if (p.failed) ERROR else fb::BLACK, TAGBG);
	} else if (k != 0) {
		write(4, y + 3, html::target(&p.doc, &p.doc.links[k - 1]),
			LINK, TAGBG);
	} else {
		write(4, y + 3, p.doc.title[..p.doc.ntitle], fb::BLACK, TAGBG);
	};
};

fn draw() void = {
	const p = &pages[shown];
	fb::attach(pixels, width, height);
	draw_head(p);
	draw_body(p);
	draw_foot(p);
	flip();
};

fn last_top(p: *page) size = {
	const n = rows();
	return if (len(p.lines) > n) len(p.lines) - n else 0;
};

fn scroll(p: *page, by: int) void = {
	const at = p.top: int + by;
	p.top = if (at < 0) 0 else at: size;
	if (p.top > last_top(p)) {
		p.top = last_top(p);
	};
};

fn pick(p: *page, step: int) void = {
	const n = len(p.doc.links): int;
	if (n == 0) {
		return;
	};
	let k = p.sel: int + step;
	if (p.sel == 0) {
		k = 1;
		for (k < n && line_of(p, p.doc.links[k - 1].at) < p.top) {
			k += 1;
		};
	};
	if (k < 1 || k > n) {
		return;
	};
	p.sel = k: size;
	const at = line_of(p, p.doc.links[k - 1].at);
	if (at < p.top || at >= p.top + rows()) {
		p.top = at;
		scroll(p, 0 - rows(): int / 3);
	};
};

fn edit(m: mode) void = {
	const p = &pages[shown];
	typing = m;
	nentry = if (m == mode::URL) p.nurl else 0;
	entry[..nentry] = p.url[..nentry];
	untouched = nentry > 0;
};

fn go_home() void = {
	open(&pages[shown], [], void);
	edit(mode::SEARCH);
};

fn enter() void = {
	const p = &pages[shown];
	const was = typing;
	typing = mode::READ;
	if (nentry == 0) {
		return;
	};
	let url: [http::MAXURL]u8 = [0...];
	const n = if (was == mode::SEARCH) search_url(entry[..nentry], url[..])
		else http::typed(entry[..nentry], url[..]);
	if (n == 0) {
		fail(p, "bad address");
		return;
	};
	open(p, url[..n], void);
};

fn run(i: size) void = {
	const p = &pages[shown];
	switch (i) {
	case 0 =>
		again(p, -1);
	case 1 =>
		again(p, 1);
	case 2 =>
		again(p, 0);
	case 3 =>
		if (new_page()) {
			go_home();
		};
	case 4 =>
		shown = (shown + 1) % npages;
	case 5 =>
		close_page();
	case 6 =>
		edit(mode::SEARCH);
	case =>
		rt::exit();
	};
};

fn type_key(c: u8) void = {
	switch (c) {
	case '\n', '\r' =>
		enter();
	case '\b', 0x7F =>
		nentry = if (untouched || nentry == 0) 0 else nentry - 1;
		untouched = false;
	case =>
		if (untouched) {
			nentry = 0;
			untouched = false;
		};
		if (c >= ' ' && c < 0x7F && nentry < len(entry)) {
			entry[nentry] = c;
			nentry += 1;
		};
	};
};

fn read_key(p: *page, c: u8) void = {
	switch (c) {
	case '\t', 'n' =>
		pick(p, 1);
	case 'p' =>
		pick(p, -1);
	case '\n', '\r', 'o' =>
		if (p.sel != 0) {
			follow(p, html::target(&p.doc, &p.doc.links[p.sel - 1]),
				c == 'o');
		};
	case 'b', '\b' =>
		run(0);
	case 'f' =>
		run(1);
	case 'r' =>
		run(2);
	case 'w' =>
		run(3);
	case 't' =>
		run(4);
	case 'x' =>
		run(5);
	case 's', '/' =>
		run(6);
	case 'q' =>
		run(7);
	case 'l' =>
		edit(mode::URL);
	case ' ' =>
		scroll(p, rows(): int - 1);
	case => void;
	};
};

fn next_byte() u8 = {
	let c = rt::readchr();
	if (c == 0) {
		_ = rt::sleep_ms(10);
		c = rt::readchr();
	};
	return c;
};

fn special(p: *page) void = {
	let c = next_byte();
	if (c != '[') {
		typing = mode::READ;
		p.stopped = true;
		return;
	};
	c = next_byte();
	const page = rows(): int - 1;
	switch (c) {
	case 'A' =>
		scroll(p, -1);
	case 'B' =>
		scroll(p, 1);
	case '1' =>
		p.top = 0;
	case '4' =>
		p.top = last_top(p);
	case '5' =>
		scroll(p, 0 - page);
	case '6' =>
		scroll(p, page);
	case => void;
	};
	if (c >= '0' && c <= '9') {
		next_byte();
	};
};

fn key(c: u8) void = {
	const p = &pages[shown];
	p.goal = 0;
	p.nnote = 0;
	p.failed = false;
	if (c == 0x1B) {
		special(p);
	} else if (typing != mode::READ) {
		type_key(c);
	} else {
		read_key(p, c);
	};
};

fn link_under(p: *page, x: size, y: size) size = {
	if (x < LEFT || y < TOP || y >= TOP + rows() * fb::CH) {
		return 0;
	};
	const n = p.top + (y - TOP) / fb::CH;
	if (n >= len(p.lines)) {
		return 0;
	};
	const d = &p.doc;
	const l = &p.lines[n];
	if (l.pic != 0) {
		return if (x < LEFT + p.pics[l.pic - 1].w)
			d.images[l.pic - 1].link else 0;
	};
	let s = l.span;
	const from = LEFT + indent_of(&d.spans[s], columns()) * fb::CW;
	let col = 0z;
	for (let i = l.at; i < l.end; i += 1) {
		for (s + 1 < len(d.spans) && d.spans[s + 1].at <= i) {
			s += 1;
		};
		const w = if (d.text[i] == '\t' && col > 0) STOP - col % STOP
			else 1z;
		if (x >= from + col * fb::CW && x < from + (col + w) * fb::CW) {
			return d.spans[s].link;
		};
		col += w;
	};
	return 0;
};

fn drag(p: *page, y: size) void = {
	const high = rows() * fb::CH - 1;
	const at = if (y < TOP) 0z else if (y - TOP > high) high else y - TOP;
	p.top = last_top(p) * at / high;
};

fn press(p: *page, x: size, y: size, other: bool) void = {
	p.goal = 0;
	p.nnote = 0;
	p.failed = false;
	if (y < URLY) {
		typing = mode::READ;
		for (let i = 0z; i < len(commands); i += 1) {
			if (x >= command_x(i) && x < command_x(i + 1) - fb::CW) {
				run(i);
				return;
			};
		};
		return;
	};
	if (y < TOP) {
		if (typing == mode::READ) {
			edit(mode::URL);
		};
		return;
	};
	typing = mode::READ;
	if (x < BAR) {
		dragging = true;
		drag(p, y);
		return;
	};
	const k = link_under(p, x, y);
	if (k != 0) {
		p.sel = k;
		follow(p, html::target(&p.doc, &p.doc.links[k - 1]), other);
	};
};

fn pointer() bool = {
	let any = false;
	let ev: [8]u8 = [0...];
	for (rt::readfile("/dev/winmouse", ev[..]) == 8) {
		any = true;
		const x = ev[0]: size | ev[1]: size << 8;
		const y = ev[2]: size | ev[3]: size << 8;
		if ((ev[4] & 0x18) != 0) {
			scroll(&pages[shown], if ((ev[4] & 0x08) != 0) -3 else 3);
			continue;
		};
		const now = ev[4]: u64;
		const went = now & ~buttons;
		buttons = now;
		hover = 0;
		const p = &pages[shown];
		if (now == 0) {
			dragging = false;
			hover = link_under(p, x, y);
		} else if (dragging) {
			drag(p, y);
		} else if (went != 0) {
			press(p, x, y, went != 1);
		};
	};
	return any;
};

fn resized() bool = {
	let w = 0z;
	let h = 0z;
	let id = 0u64;
	if (!window(&w, &h, &id) || (w == width && h == height)) {
		return false;
	};
	width = w;
	height = h;
	for (let i = 0z; i < npages; i += 1) {
		relayout(&pages[i]);
	};
	return true;
};

export @symbol("main") fn main() void = {
	const name = "abaco";
	if (rt::writefile("/dev/win", bytes(name)) == 0
			|| !window(&width, &height, &surface)) {
		rt::println("abaco: no desktop, start one with wm");
		rt::exit_with(1);
	};
	pixels = rt::surface_map(surface: size);
	if (pixels == 0) {
		rt::println("abaco: cannot map the window");
		rt::exit_with(1);
	};
	draw();
	const a = rt::arg();
	if (len(a) > 0) {
		let url: [http::MAXURL]u8 = [0...];
		const n = http::typed(bytes(a), url[..]);
		if (n == 0) {
			fail(&pages[0], "bad address");
		} else {
			open(&pages[0], url[..n], void);
		};
	} else {
		go_home();
	};
	draw();
	for (true) {
		let work = pointer();
		for (let c = rt::readchr(); c != 0; c = rt::readchr()) {
			key(c);
			work = true;
		};
		if (resized() || work) {
			draw();
		};
		const p = &pages[shown];
		if (!work && pending_pics(p)) {
			load_pic(p);
			draw();
		} else {
			_ = rt::sleep_ms(15);
		};
	};
};
