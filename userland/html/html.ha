use lib;

export def BOLD: u8 = 1;
export def RULE: u8 = 2;

export type span = struct {
	at: size,
	link: size,
	indent: size,
	style: u8,
};

export type link = struct {
	at: size,
	from: size,
	to: size,
};

export type image = struct {
	at: size,
	end: size,
	from: size,
	to: size,
	link: size,
	w: size,
	h: size,
};

export type doc = struct {
	text: []u8,
	spans: []span,
	refs: []u8,
	links: []link,
	names: []link,
	images: []image,
	title: [96]u8,
	ntitle: size,
	base: link,
	full: bool,
	cur: span,
	gap: size,
	space: bool,
	inside: bool,
	pre: bool,
	first: bool,
	cells: size,
	lists: [8]size,
	depth: size,
};

fn bytes(s: str) []u8 = *(&s: *[]u8);

export fn reset(d: *doc) void = {
	d.text = d.text[..0];
	d.spans = d.spans[..0];
	d.refs = d.refs[..0];
	d.links = d.links[..0];
	d.names = d.names[..0];
	d.images = d.images[..0];
	d.ntitle = 0;
	d.base = link { ... };
	d.full = false;
	d.cur = span { ... };
	d.gap = 0;
	d.space = false;
	d.inside = false;
	d.pre = false;
	d.first = false;
	d.cells = 0;
	d.depth = 0;
};

export fn target(d: *doc, l: *link) []u8 = d.refs[l.from..l.to];

fn raw(d: *doc, c: u8) void = {
	if (append(d.text, c) is nomem) {
		d.full = true;
	};
};

export fn picture(d: *doc, ref: []u8, alt: []u8, w: size, h: size) void = {
	const from = len(d.refs);
	const m = image {
		at = here(d),
		from = from,
		link = d.cur.link,
		w = w,
		h = h,
		...
	};
	if (!keep(d, ref) || append(d.images, m) is nomem) {
		d.full = true;
		return;
	};
	const k = len(d.images) - 1;
	d.images[k].to = len(d.refs);
	d.images[k].end = m.at;
	if (len(alt) > 0) {
		put(d, '[');
		words(d, alt);
		put(d, ']');
		d.images[k].end = len(d.text);
	};
};

fn mark(d: *doc) void = {
	const n = len(d.spans);
	d.cur.at = len(d.text);
	if (n > 0) {
		const last = &d.spans[n - 1];
		if (last.link == d.cur.link && last.indent == d.cur.indent
				&& last.style == d.cur.style) {
			return;
		};
	};
	if (append(d.spans, d.cur) is nomem) {
		d.full = true;
	};
};

fn put(d: *doc, c: u8) void = {
	if (d.gap > 0 && len(d.text) > 0) {
		for (let i = 0z; i < d.gap; i += 1) {
			raw(d, '\n');
		};
	} else if (d.space && len(d.text) > 0) {
		const last = d.text[len(d.text) - 1];
		if (last != '\n' && last != '\t' && last != ' ') {
			if (d.cur.link == 0) {
				mark(d);
			};
			raw(d, ' ');
		};
	};
	d.gap = 0;
	d.space = false;
	d.inside = false;
	mark(d);
	raw(d, c);
};

export fn gap(d: *doc, n: size) void = {
	d.space = false;
	if (!d.inside && d.gap < n) {
		d.gap = n;
	};
};

export fn style(d: *doc, s: u8) void = d.cur.style = s;

fn here(d: *doc) size = {
	if (len(d.text) == 0) {
		return 0;
	};
	return len(d.text) + (if (d.gap > 0) d.gap else if (d.space) 1z else 0z);
};

export fn open_link(d: *doc, ref: []u8) void = {
	const from = len(d.refs);
	const at = here(d);
	if (!keep(d, ref) || append(d.links, link {
				at = at,
				from = from,
				to = len(d.refs),
			}) is nomem) {
		d.full = true;
		return;
	};
	d.cur.link = len(d.links);
};

export fn close_link(d: *doc) void = d.cur.link = 0;

fn space(c: u8) bool = c == ' ' || (c >= '\t' && c <= '\r');

fn blank(d: *doc, c: u8) void = {
	if (!d.pre) {
		d.space = true;
		return;
	};
	if (c == '\n') {
		d.gap += 1;
	} else if (c == '\t') {
		let col = 0z;
		for (col < len(d.text) && d.gap == 0
				&& d.text[len(d.text) - 1 - col] != '\n') {
			col += 1;
		};
		for (let i = col % 8; i < 8; i += 1) {
			put(d, ' ');
		};
	} else if (c != '\r') {
		put(d, ' ');
	};
};

fn show(d: *doc, code: u32) void = {
	let one: [1]u8 = [0];
	const s = ascii(code, one[..]);
	for (let i = 0z; i < len(s); i += 1) {
		put(d, s[i]);
	};
};

export fn words(d: *doc, b: []u8) void = {
	let i = 0z;
	for (i < len(b)) {
		i += word(d, b[i..]);
	};
};

fn word(d: *doc, b: []u8) size = {
	if (space(b[0])) {
		blank(d, b[0]);
		return 1;
	};
	let code = 0u32;
	let n = 0z;
	if (b[0] == '&') {
		n = entity(b, &code, true);
	};
	if (n == 0) {
		n = decode(b, &code);
	};
	show(d, code);
	return n;
};

export fn plain(d: *doc, b: []u8) void = {
	d.pre = true;
	let i = 0z;
	for (i < len(b)) {
		if (space(b[i])) {
			blank(d, b[i]);
			i += 1;
			continue;
		};
		let code = 0u32;
		i += decode(b[i..], &code);
		show(d, code);
	};
};
