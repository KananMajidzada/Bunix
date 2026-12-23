use html;
use http;
use lib;

def SITE: str = "https://wiby.me/";
def QUERY: str = "https://wiby.me/json/?q=";
def DEEP: int = 16;

type cursor = struct {
	b: []u8,
	at: size,
	bad: bool,
};

type hit = struct {
	url: []u8,
	title: []u8,
	about: []u8,
	snippet: []u8,
};

fn is_search(url: []u8) bool = lib::has_prefix(url, bytes(QUERY));

fn search_url(words: []u8, out: []u8) size = {
	const hex = bytes("0123456789ABCDEF");
	const head = bytes(QUERY);
	out[..len(head)] = head;
	let n = len(head);
	for (let i = 0z; i < len(words); i += 1) {
		const c = words[i];
		if (n + 3 > len(out)) {
			return 0;
		};
		if (c == ' ') {
			out[n] = '+';
			n += 1;
		} else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
				|| (c >= '0' && c <= '9')) {
			out[n] = c;
			n += 1;
		} else {
			out[n] = '%';
			out[n + 1] = hex[c >> 4];
			out[n + 2] = hex[c & 15];
			n += 3;
		};
	};
	return n;
};

fn skip_space(c: *cursor) void = {
	for (c.at < len(c.b) && c.b[c.at] <= ' ') {
		c.at += 1;
	};
};

fn take(c: *cursor, want: u8) bool = {
	skip_space(c);
	if (c.at < len(c.b) && c.b[c.at] == want) {
		c.at += 1;
		return true;
	};
	return false;
};

fn unhex(c: u8) u32 = {
	if (c >= '0' && c <= '9') {
		return c - '0';
	};
	if (c >= 'a' && c <= 'f') {
		return c - 'a' + 10;
	};
	if (c >= 'A' && c <= 'F') {
		return c - 'A' + 10;
	};
	return 16;
};

fn escape(c: *cursor, out: size) size = {
	const kind = c.b[c.at];
	c.at += 1;
	if (kind != 'u') {
		c.b[out] = switch (kind) {
		case 'n', 't', 'r', 'b', 'f' =>
			yield ' ';
		case '"', '\\', '/' =>
			yield kind;
		case =>
			c.bad = true;
			yield ' ';
		};
		return 1;
	};
	let v = 0u32;
	for (let i = 0; i < 4; i += 1) {
		const d = if (c.at < len(c.b)) unhex(c.b[c.at]) else 16u32;
		if (d == 16) {
			c.bad = true;
			return 0;
		};
		v = v * 16 + d;
		c.at += 1;
	};
	if (v < 0x80) {
		c.b[out] = v: u8;
		return 1;
	};
	if (v < 0x800) {
		c.b[out] = 0xC0 | (v >> 6): u8;
		c.b[out + 1] = 0x80 | (v & 0x3F): u8;
		return 2;
	};
	c.b[out] = 0xE0 | (v >> 12): u8;
	c.b[out + 1] = 0x80 | (v >> 6 & 0x3F): u8;
	c.b[out + 2] = 0x80 | (v & 0x3F): u8;
	return 3;
};

fn text(c: *cursor) []u8 = {
	if (!take(c, '"')) {
		c.bad = true;
		return [];
	};
	const from = c.at;
	let n = from;
	for (!c.bad && c.at < len(c.b)) {
		const b = c.b[c.at];
		c.at += 1;
		if (b == '"') {
			return c.b[from..n];
		};
		if (b == '\\' && c.at < len(c.b)) {
			n += escape(c, n);
		} else {
			c.b[n] = b;
			n += 1;
		};
	};
	c.bad = true;
	return [];
};

fn skip_value(c: *cursor, depth: int) void = {
	skip_space(c);
	if (depth == 0 || c.at >= len(c.b)) {
		c.bad = true;
		return;
	};
	const kind = c.b[c.at];
	if (kind == '"') {
		text(c);
		return;
	};
	if (kind != '{' && kind != '[') {
		const from = c.at;
		for (c.at < len(c.b) && c.b[c.at] > ' ' && c.b[c.at] != ','
				&& c.b[c.at] != '}' && c.b[c.at] != ']') {
			c.at += 1;
		};
		c.bad = c.at == from;
		return;
	};
	c.at += 1;
	const end = if (kind == '{') '}': u8 else ']': u8;
	if (take(c, end)) {
		return;
	};
	for (!c.bad) {
		if (kind == '{') {
			text(c);
			if (!take(c, ':')) {
				c.bad = true;
				return;
			};
		};
		skip_value(c, depth - 1);
		if (take(c, end)) {
			return;
		};
		if (!take(c, ',')) {
			c.bad = true;
		};
	};
};

fn read_hit(c: *cursor, h: *hit) void = {
	if (!take(c, '{')) {
		c.bad = true;
		return;
	};
	if (take(c, '}')) {
		return;
	};
	for (!c.bad) {
		const key = text(c);
		if (!take(c, ':')) {
			c.bad = true;
			return;
		};
		skip_space(c);
		if (c.at < len(c.b) && c.b[c.at] == '"') {
			const v = text(c);
			if (lib::str_eq(key, bytes("URL"))) {
				h.url = v;
			} else if (lib::str_eq(key, bytes("Title"))) {
				h.title = v;
			} else if (lib::str_eq(key, bytes("Description"))) {
				h.about = v;
			} else if (lib::str_eq(key, bytes("Snippet"))) {
				h.snippet = v;
			};
		} else {
			skip_value(c, DEEP);
		};
		if (take(c, '}')) {
			return;
		};
		if (!take(c, ',')) {
			c.bad = true;
		};
	};
};

fn show_hit(d: *html::doc, h: *hit) void = {
	html::gap(d, 2);
	html::open_link(d, h.url);
	html::words(d, if (len(h.title) > 0) h.title else h.url);
	html::close_link(d);
	html::gap(d, 1);
	html::words(d, h.url);
	html::gap(d, 1);
	html::words(d, if (len(h.about) > 0) h.about else h.snippet);
};

fn query_end(url: []u8) size = {
	let n = len(QUERY);
	for (n < len(url) && url[n] != '&') {
		n += 1;
	};
	return n;
};

fn show_query(d: *html::doc, q: []u8) void = {
	let i = 0z;
	let one: [1]u8 = [0];
	for (i < len(q)) {
		one[0] = if (q[i] == '+') ' ' else q[i];
		if (q[i] == '%' && i + 2 < len(q)) {
			one[0] = (unhex(q[i + 1]) << 4 | unhex(q[i + 2])): u8;
			i += 2;
		};
		html::plain(d, one[..]);
		i += 1;
	};
	d.pre = false;
};

fn next_page(d: *html::doc, url: []u8) void = {
	const end = query_end(url);
	let page: u64 = 1;
	if (lib::has_prefix(url[end..], bytes("&p="))) {
		_ = lib::number(url[end + 3..], &page);
	};
	let next: [http::MAXURL + 24]u8 = [0...];
	next[..end] = url[..end];
	next[end..end + 3] = bytes("&p=");
	const n = end + 3 + digits(next[end + 3..], page + 1);
	html::gap(d, 2);
	html::open_link(d, next[..n]);
	html::words(d, bytes("More results"));
	html::close_link(d);
};

fn show_home(d: *html::doc) void = {
	html::style(d, html::BOLD);
	html::words(d, bytes("Search with Wiby"));
	html::style(d, 0);
	html::gap(d, 2);
	html::words(d, bytes("Type some words and press Enter."));
	html::gap(d, 1);
	html::words(d, bytes("For an address, press Esc and then l."));
};

fn show_results(d: *html::doc, url: []u8, src: []u8) bool = {
	let c = cursor { b = src, ... };
	html::style(d, html::BOLD);
	html::words(d, bytes("Search: "));
	show_query(d, url[len(QUERY)..query_end(url)]);
	html::style(d, 0);
	html::gap(d, 1);
	html::words(d, bytes("Results from "));
	html::open_link(d, bytes(SITE));
	html::words(d, bytes("wiby.me"));
	html::close_link(d);
	if (!take(&c, '[')) {
		return false;
	};
	let hits = 0z;
	if (!take(&c, ']')) {
		for (true) {
			let h = hit { ... };
			read_hit(&c, &h);
			if (c.bad) {
				return false;
			};
			if (len(h.url) > 0) {
				show_hit(d, &h);
				hits += 1;
			};
			if (take(&c, ']')) {
				break;
			};
			if (!take(&c, ',')) {
				return false;
			};
		};
	};
	if (hits == 0) {
		html::gap(d, 2);
		html::words(d, bytes("Nothing was found."));
	} else {
		next_page(d, url);
	};
	return true;
};
