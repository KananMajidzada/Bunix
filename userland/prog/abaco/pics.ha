use fb;
use html;
use http;
use image;
use rt;

def POOL: size = 6 << 20;
def TALL: size = 4096;

type pic = struct {
	at: size,
	w: size,
	h: size,
};

let pool: uintptr = 0;
let pooled: size = 0;

fn drop_pics(p: *page) void = {
	for (let i = len(p.pics); i > 0; i -= 1) {
		const c = p.pics[i - 1];
		const n = c.w * c.h * 4;
		if (n == 0) {
			continue;
		};
		const to = pool + c.at: uintptr;
		rt::memmove(to: *opaque, (to + n: uintptr): *opaque,
			pooled - c.at - n);
		pooled -= n;
		for (let k = 0z; k < npages; k += 1) {
			const q = &pages[k];
			for (let j = 0z; j < len(q.pics); j += 1) {
				if (q.pics[j].at > c.at) {
					q.pics[j].at -= n;
				};
			};
		};
	};
	p.pics = p.pics[..0];
};

fn add_pic(p: *page, src: []u8, w: size, h: size) bool = {
	if (pool == 0) {
		pool = rt::page_alloc((POOL / 4096): u64);
		if (pool == 0) {
			p.stopped = true;
			return false;
		};
	};
	let c = pic { at = pooled, w = w, h = h };
	const shown = image::load(src, pool + pooled: uintptr,
			(POOL - pooled) / 4, columns() * fb::CW, &c.w, &c.h)
		&& c.w > 2 && c.h > 2 && c.h <= TALL;
	if (!shown) {
		c.w = 0;
		c.h = 0;
	};
	if (append(p.pics, c) is nomem) {
		p.stopped = true;
		return false;
	};
	pooled += c.w * c.h * 4;
	return shown;
};

fn pending_pics(p: *page) bool =
	!p.stopped && len(p.pics) < len(p.doc.images);

fn load_pic(p: *page) void = {
	const i = len(p.pics);
	const m = &p.doc.images[i];
	const quiet = p.nnote == 0;
	if (quiet) {
		say_count(p, "loading picture ", i + 1, " (Esc stops)");
		draw();
	};
	let url: [http::MAXURL]u8 = [0...];
	const n = resolve(p, p.doc.refs[m.from..m.to], url[..]);
	let body: []u8 = [];
	if (n > 0 && http::secure(url[..n]) == http::secure(p.url[..p.nurl])
			&& http::open(&conn, url[..n]) && conn.status == 200) {
		match (receive(p, false)) {
		case let b: []u8 =>
			body = b;
		case void => void;
		};
	};
	http::close(&conn);
	if (add_pic(p, body, m.w, m.h)) {
		relayout(p);
		if (p.goal > p.top) {
			p.top = p.goal;
			scroll(p, 0);
		};
	};
	if (quiet) {
		p.nnote = 0;
	};
};

fn draw_pic(p: *page, l: *line, y: size) void = {
	const c = &p.pics[l.pic - 1];
	const m = &p.doc.images[l.pic - 1];
	const left = c.h - l.row * fb::CH;
	const high = if (left < fb::CH) left else fb::CH;
	const room = width - LEFT;
	const w = if (c.w < room) c.w else room;
	fb::blit(LEFT, y, w, high, pool + (c.at + l.row * fb::CH * c.w * 4): uintptr,
		c.w * 4);
	if (m.link == 0) {
		return;
	};
	const color = if (m.link == p.sel) fb::BLACK else LINK;
	const edge = if (m.link == p.sel) 3z else 1z;
	fb::fill(LEFT, y, edge, high, color);
	fb::fill(LEFT + w - edge, y, edge, high, color);
	if (l.row == 0) {
		fb::fill(LEFT, y, w, edge, color);
	};
	if (left <= fb::CH && high >= edge) {
		fb::fill(LEFT, y + high - edge, w, edge, color);
	};
};
