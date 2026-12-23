use fb;
use html;
use http;
use lib;
use rt;

def MAXPAGES: size = 4;
def HISTORY: size = 32;
def MAXSRC: size = 1 << 20;
def STOP: size = 16;

type line = struct {
	at: size,
	end: size,
	span: size,
	pic: size,
	row: size,
};

type visit = struct {
	url: []u8,
	top: size,
};

type page = struct {
	doc: html::doc,
	lines: []line,
	pics: []pic,
	stopped: bool,
	url: [http::MAXURL]u8,
	nurl: size,
	top: size,
	goal: size,
	sel: size,
	past: [HISTORY]visit,
	npast: size,
	now: size,
	note: [96]u8,
	nnote: size,
	failed: bool,
};

let pages: [MAXPAGES]page = [page { ... }...];
let npages: size = 1;
let shown: size = 0;

let conn: http::conn = http::conn { sock = -1, ... };
let src: uintptr = 0;

fn bytes(s: str) []u8 = *(&s: *[]u8);

fn digits(out: []u8, v: u64) size = {
	let n = 1z;
	for (let r = v / 10; r > 0; r /= 10) {
		n += 1;
	};
	let r = v;
	for (let i = n; i > 0; i -= 1) {
		out[i - 1] = '0' + (r % 10): u8;
		r /= 10;
	};
	return n;
};

fn say(p: *page, parts: str...) void = {
	p.nnote = 0;
	for (let i = 0z; i < len(parts); i += 1) {
		const b = bytes(parts[i]);
		for (let k = 0z; k < len(b) && p.nnote < len(p.note); k += 1) {
			p.note[p.nnote] = b[k];
			p.nnote += 1;
		};
	};
};

fn fail(p: *page, parts: str...) bool = {
	say(p, parts...);
	p.failed = true;
	return false;
};

fn say_count(p: *page, before: str, n: u64, after: str) void = {
	let buf: [20]u8 = [0...];
	const d = buf[..digits(buf[..], n)];
	say(p, before, *(&d: *str), after);
};

fn layout(p: *page, cols: size) void = {
	const d = &p.doc;
	const text = d.text;
	p.lines = p.lines[..0];
	let s = 0z;
	let i = 0z;
	let k = 0z;
	for (i < len(text) || k < len(p.pics)) {
		if (k < len(p.pics) && p.pics[k].h == 0) {
			k += 1;
			continue;
		};
		const next = if (k < len(p.pics)) d.images[k].at else len(text);
		if (i >= next || i >= len(text)) {
			if (!pic_lines(p, k)) {
				return;
			};
			if (d.images[k].end > i) {
				i = d.images[k].end;
			};
			k += 1;
			if (i < len(text) && text[i] == ' ') {
				i += 1;
			};
			continue;
		};
		for (s + 1 < len(d.spans) && d.spans[s + 1].at <= i) {
			s += 1;
		};
		const room = cols - indent_of(&d.spans[s], cols);
		let split = i;
		let col = 0z;
		let j = i;
		for (j < next && j < len(text) && text[j] != '\n') {
			const tab = text[j] == '\t' && col > 0;
			const w = if (tab) STOP - col % STOP else 1z;
			if (col + w > room) {
				break;
			};
			if (text[j] == ' ' || tab) {
				split = j + 1;
			};
			col += w;
			j += 1;
		};
		if (j < next && j < len(text) && text[j] > ' ' && split > i) {
			j = split;
		};
		if (append(p.lines, line {
					at = i,
					end = j,
					span = s,
					...
				}) is nomem) {
			d.full = true;
			return;
		};
		if (j < len(text) && text[j] <= ' ') {
			j += 1;
		};
		i = j;
	};
};

fn pic_lines(p: *page, k: size) bool = {
	const at = p.doc.images[k].at;
	const n = (p.pics[k].h + fb::CH - 1) / fb::CH;
	for (let row = 0z; row < n; row += 1) {
		if (append(p.lines, line {
					at = at,
					end = at,
					pic = k + 1,
					row = row,
					...
				}) is nomem) {
			p.doc.full = true;
			return false;
		};
	};
	return true;
};

fn relayout(p: *page) void = {
	if (len(p.lines) == 0) {
		layout(p, columns());
		return;
	};
	const at = p.lines[p.top].at;
	const past = p.top - line_of(p, at);
	layout(p, columns());
	p.top = line_of(p, at) + past;
	scroll(p, 0);
};

fn indent_of(s: *html::span, cols: size) size =
	if (s.indent < cols / 2) s.indent else cols / 2;

fn line_of(p: *page, at: size) size = {
	let n = 0z;
	for (n + 1 < len(p.lines) && p.lines[n + 1].at <= at) {
		n += 1;
	};
	for (n > 0 && p.lines[n - 1].at == p.lines[n].at) {
		n -= 1;
	};
	return n;
};

fn go_to_anchor(p: *page, name: []u8) void = {
	for (let i = 0z; i < len(p.doc.names); i += 1) {
		const n = &p.doc.names[i];
		if (lib::str_eq(html::target(&p.doc, n), name)) {
			p.top = line_of(p, n.at);
			return;
		};
	};
	if (len(name) == 0) {
		p.top = 0;
	};
};

fn is_kind(kind: []u8, want: str) bool = lib::contains(kind, bytes(want));

fn receive(p: *page, loud: bool) ([]u8 | void) = {
	if (src == 0) {
		src = rt::page_alloc((MAXSRC / 4096): u64);
		if (src == 0) {
			conn.error = "out of memory";
			return;
		};
	};
	const buf = (src: *[MAXSRC]u8)[..];
	let n = 0z;
	let told = 0z;
	for (n < len(buf)) {
		const got = http::read(&conn, buf[n..]);
		if (got < 0) {
			return;
		};
		if (got == 0) {
			break;
		};
		n += got: size;
		if (loud && n - told > 32768) {
			told = n;
			say_count(p, "loading, ", n / 1024, " KB (Esc stops)");
			draw();
		};
		if (rt::peekchr() == 0x1B && rt::readchr() == 0x1B
				&& next_byte() != '[') {
			conn.error = "stopped";
			p.stopped = true;
			return;
		};
	};
	return buf[..n];
};

fn clear(p: *page, url: []u8) void = {
	html::reset(&p.doc);
	drop_pics(p);
	p.stopped = false;
	p.top = 0;
	p.goal = 0;
	p.sel = 0;
	p.nurl = len(url);
	p.url[..p.nurl] = url;
	say(p, "");
};

fn fetch(p: *page, url: []u8) bool = {
	p.failed = false;
	if (len(url) == 0) {
		clear(p, url);
		show_home(&p.doc);
		layout(p, columns());
		return true;
	};
	say(p, "opening ", *(&url: *str));
	draw();
	defer http::close(&conn);
	if (!http::open(&conn, url)) {
		return fail(p, conn.error);
	};
	const kind = match (http::header(&conn, "content-type")) {
	case let v: []u8 =>
		yield v;
	case void =>
		yield bytes("text/html");
	};
	const found = is_search(conn.url[..conn.nurl]) && conn.status == 200;
	const web = is_kind(kind, "html") || is_kind(kind, "xml");
	const pic = is_kind(kind, "image/");
	if (!found && !web && !pic && !is_kind(kind, "text/")) {
		return fail(p, "cannot show ", *(&kind: *str));
	};
	const body = match (receive(p, true)) {
	case let b: []u8 =>
		yield b;
	case void =>
		return fail(p, conn.error);
	};
	const d = &p.doc;
	clear(p, conn.url[..conn.nurl]);
	if (found) {
		if (!show_results(d, p.url[..p.nurl], body)) {
			html::reset(d);
			fail(p, "wiby.me sent a reply that makes no sense");
		};
	} else if (web) {
		html::parse(d, body);
	} else if (pic) {
		html::picture(d, p.url[..p.nurl], [], 0, 0);
		if (!add_pic(p, body, 0, 0)) {
			fail(p, "cannot read this picture");
		};
	} else {
		html::plain(d, body);
	};
	layout(p, columns());
	if (conn.status != 200) {
		say_count(p, "the server answered ", conn.status, "");
		p.failed = true;
	} else if (d.full) {
		fail(p, "out of memory, the rest is missing");
	} else if (len(body) == MAXSRC) {
		fail(p, "the page is over 1 MB, the rest is missing");
	} else if (!p.failed && len(d.text) == 0 && len(d.images) == 0) {
		say(p, "the page has no text");
	};
	return true;
};

fn remember(p: *page) void = {
	if (p.npast > 0) {
		p.now += 1;
	};
	if (p.now == HISTORY) {
		const first = p.past[0];
		for (let i = 1z; i < HISTORY; i += 1) {
			p.past[i - 1] = p.past[i];
		};
		p.now -= 1;
		p.past[p.now] = first;
	};
	const v = &p.past[p.now];
	v.top = 0;
	v.url = v.url[..0];
	if (append(v.url, p.url[..p.nurl]...) is nomem) {
		fail(p, "out of memory");
	};
	p.npast = p.now + 1;
};

fn leave(p: *page) void = {
	if (p.npast > 0) {
		p.past[p.now].top = p.top;
	};
};

fn open(p: *page, url: []u8, name: ([]u8 | void)) void = {
	leave(p);
	if (!fetch(p, url)) {
		return;
	};
	remember(p);
	match (name) {
	case let n: []u8 =>
		go_to_anchor(p, n);
	case void => void;
	};
};

fn again(p: *page, step: int) void = {
	if (p.npast == 0) {
		return;
	};
	const at = p.now: int + step;
	if (at < 0 || at >= p.npast: int) {
		say(p, if (step < 0) "this is the first page"
			else "this is the last page");
		return;
	};
	leave(p);
	const v = &p.past[at];
	if (fetch(p, v.url)) {
		p.now = at: size;
		p.goal = v.top;
		p.top = v.top;
		scroll(p, 0);
	};
};

fn follow(p: *page, ref: []u8, other: bool) void = {
	let cut = 0z;
	for (cut < len(ref) && ref[cut] != '#') {
		cut += 1;
	};
	const name: ([]u8 | void) = if (cut < len(ref)) ref[cut + 1..] else void;
	if (cut == 0 && len(ref) > 0 && !other) {
		go_to_anchor(p, ref[1..]);
		return;
	};
	let url: [http::MAXURL]u8 = [0...];
	const m = resolve(p, ref, url[..]);
	if (m == 0) {
		fail(p, "cannot open ", *(&ref: *str));
		return;
	};
	if (!other) {
		open(p, url[..m], name);
	} else if (new_page()) {
		open(&pages[shown], url[..m], name);
	};
};

fn resolve(p: *page, ref: []u8, out: []u8) size = {
	const d = &p.doc;
	let base: [http::MAXURL]u8 = [0...];
	let n = 0z;
	if (d.base.to > d.base.from) {
		n = http::join(p.url[..p.nurl], html::target(d, &d.base), base[..]);
	};
	if (n == 0) {
		n = p.nurl;
		base[..n] = p.url[..n];
	};
	return http::join(base[..n], ref, out);
};

fn new_page() bool = {
	if (npages == MAXPAGES) {
		return fail(&pages[shown], "close a page first");
	};
	shown = npages;
	npages += 1;
	const p = &pages[shown];
	html::reset(&p.doc);
	p.lines = p.lines[..0];
	p.stopped = false;
	p.nurl = 0;
	p.top = 0;
	p.goal = 0;
	p.sel = 0;
	p.npast = 0;
	p.now = 0;
	p.failed = false;
	say(p, "");
	return true;
};

fn close_page() void = {
	drop_pics(&pages[shown]);
	npages -= 1;
	if (npages == 0) {
		rt::exit();
	};
	const old = pages[shown];
	for (let i = shown; i < npages; i += 1) {
		pages[i] = pages[i + 1];
	};
	pages[npages] = old;
	if (shown == npages) {
		shown -= 1;
	};
};
