use lib;
use rt;

// A tiny text browser: www <url> fetches the page, prints it without
// tags, lists its links, and follows the number typed at the prompt.

let linkbuf: [16][256]u8 = [[0...]...];
let linklens: [16]size = [0...];
let linebuf: [256]u8 = [0...];

fn copy_into(dst: []u8, src: []u8) size = {
	let n = len(src);
	if (n > len(dst)) {
		n = len(dst);
	};
	for (let i = 0z; i < n; i += 1) {
		dst[i] = src[i];
	};
	return n;
};

fn parse_url(url: []u8, host: []u8, hlen: *size, port: *u64,
		path: []u8, plen: *size) bool = {
	let u = url;
	const pfx = "http://";
	const pb = *(&pfx: *[]u8);
	if (lib::has_prefix(u, pb)) {
		u = u[len(pb)..];
	};
	let slash = len(u);
	for (let i = 0z; i < len(u); i += 1) {
		if (u[i] == ('/': u8) || u[i] == ('#': u8)) {
			slash = i;
			break;
		};
	};
	const authority = u[..slash];
	let colon = len(authority);
	for (let i = 0z; i < len(authority); i += 1) {
		if (authority[i] == (':': u8)) {
			colon = i;
			break;
		};
	};
	if (colon == 0) {
		return false;
	};
	*hlen = copy_into(host, authority[..colon]);
	*port = 80;
	if (colon < len(authority)) {
		let v: u64 = 0;
		if (lib::number(authority[colon + 1..], &v) != 0 && v != 0) {
			*port = v;
		};
	};
	if (slash < len(u) && u[slash] == ('/': u8)) {
		let end = len(u);
		for (let i = slash; i < len(u); i += 1) {
			if (u[i] == ('#': u8)) {
				end = i;
				break;
			};
		};
		*plen = copy_into(path, u[slash..end]);
	} else {
		path[0] = ('/': u8);
		*plen = 1;
	};
	return *hlen > 0;
};

// Collapses "." and ".." segments; the result starts with "/".
fn normalize(in: []u8, out: []u8) size = {
	let seglens: [32]size = [0...];
	let nseg = 0z;
	let ol = 0z;
	let i = 0z;
	for (i <= len(in)) {
		let start = i;
		for (i < len(in) && in[i] != ('/': u8)) {
			i += 1;
		};
		const seg = in[start..i];
		if (len(seg) > 0 && !lib::str_eq(seg, *(&".": *[]u8))) {
			if (lib::str_eq(seg, *(&"..": *[]u8))) {
				if (nseg > 0) {
					nseg -= 1;
					ol -= seglens[nseg] + 1;
				};
			} else if (nseg < 32 && ol + 1 + len(seg) <= len(out)) {
				out[ol] = ('/': u8);
				ol += 1;
				for (let k = 0z; k < len(seg); k += 1) {
					out[ol] = seg[k];
					ol += 1;
				};
				seglens[nseg] = len(seg);
				nseg += 1;
			};
		};
		i += 1;
	};
	if (ol == 0) {
		out[0] = ('/': u8);
		return 1;
	};
	return ol;
};

fn emit(ch: u8, col: *size, pending: *bool, brk: *bool) void = {
	if (ch == ('\n': u8) || ch == ('\r': u8) || ch == (' ': u8)
			|| ch == ('\t': u8)) {
		if (*col > 0) {
			*pending = true;
		};
		return;
	};
	if (*brk) {
		if (*col > 0) {
			rt::println("");
		};
		*col = 0;
		*brk = false;
		*pending = false;
	};
	if (*pending) {
		if (*col >= 76) {
			rt::println("");
			*col = 0;
		} else if (*col > 0) {
			rt::putc(' ');
			*col += 1;
		};
		*pending = false;
	};
	if (*col >= 76) {
		rt::println("");
		*col = 0;
	};
	rt::putc(ch);
	*col += 1;
};

fn ent_at(p: []u8, at: size, lit: str, outch: u8, ch: *u8) size = {
	const l = *(&lit: *[]u8);
	if (at + len(l) > len(p)) {
		return 0;
	};
	for (let i = 0z; i < len(l); i += 1) {
		if (p[at + i] != l[i]) {
			return 0;
		};
	};
	*ch = outch;
	return len(l);
};

fn body_start(p: []u8) size = {
	for (let i = 0z; i + 3 < len(p); i += 1) {
		if (p[i] == ('\r': u8) && p[i + 1] == ('\n': u8)
				&& p[i + 2] == ('\r': u8) && p[i + 3] == ('\n': u8)) {
			return i + 4;
		};
	};
	for (let i = 0z; i + 1 < len(p); i += 1) {
		if (p[i] == ('\n': u8) && p[i + 1] == ('\n': u8)) {
			return i + 2;
		};
	};
	return 0;
};

fn grab_href(tag: []u8, count: *size) void = {
	if (*count >= 16) {
		return;
	};
	const needle = "href";
	const nb = *(&needle: *[]u8);
	for (let k = 0z; k + 4 <= len(tag); k += 1) {
		if (tag[k] != nb[0] || tag[k + 1] != nb[1] || tag[k + 2] != nb[2]
				|| tag[k + 3] != nb[3]) {
			continue;
		};
		let i = k + 4;
		for (i < len(tag) && tag[i] != ('=': u8)) {
			i += 1;
		};
		if (i >= len(tag)) {
			return;
		};
		i += 1;
		for (i < len(tag) && (tag[i] == (' ': u8) || tag[i] == ('\t': u8))) {
			i += 1;
		};
		let q = 0u8;
		if (i < len(tag) && (tag[i] == ('"': u8) || tag[i] == ('\'': u8))) {
			q = tag[i];
			i += 1;
		};
		let n = 0z;
		for (i < len(tag) && tag[i] != q && tag[i] != (' ': u8)
				&& n < 255) {
			linkbuf[*count][n] = tag[i];
			n += 1;
			i += 1;
		};
		if (n > 0) {
			linklens[*count] = n;
			*count += 1;
		};
		return;
	};
};

fn print_page(page: []u8) size = {
	let count = 0z;
	for (let i = 0z; i < 16; i += 1) {
		linklens[i] = 0;
	};
	let col = 0z;
	let pending = false;
	let brk = false;
	let i = body_start(page);
	for (i < len(page)) {
		const c = page[i];
		if (c == ('<': u8)) {
			let j = i + 1;
			for (j < len(page) && page[j] != ('>': u8)) {
				j += 1;
			};
			if (j >= len(page)) {
				break;
			};
			let tag = page[i + 1..j];
			if (len(tag) > 0 && tag[0] == ('/': u8)) {
				tag = tag[1..];
			};
			if (lib::has_prefix(tag, *(&"br": *[]u8))
					|| lib::has_prefix(tag, *(&"p": *[]u8))
					|| lib::has_prefix(tag, *(&"li": *[]u8))
					|| lib::has_prefix(tag, *(&"div": *[]u8))
					|| lib::has_prefix(tag, *(&"h1": *[]u8))
					|| lib::has_prefix(tag, *(&"h2": *[]u8))
					|| lib::has_prefix(tag, *(&"h3": *[]u8))
					|| lib::has_prefix(tag, *(&"tr": *[]u8))) {
				brk = true;
			};
			grab_href(page[i + 1..j], &count);
			i = j + 1;
			continue;
		};
		if (c == ('&': u8)) {
			let ch = 0u8;
			let used = ent_at(page, i, "&amp;", ('&': u8), &ch);
			if (used == 0) {
				used = ent_at(page, i, "&lt;", ('<': u8), &ch);
			};
			if (used == 0) {
				used = ent_at(page, i, "&gt;", ('>': u8), &ch);
			};
			if (used == 0) {
				used = ent_at(page, i, "&quot;", ('"': u8), &ch);
			};
			if (used == 0) {
				used = ent_at(page, i, "&#39;", ('\'': u8), &ch);
			};
			if (used == 0) {
				used = ent_at(page, i, "&nbsp;", (' ': u8), &ch);
			};
			if (used > 0) {
				emit(ch, &col, &pending, &brk);
				i += used;
				continue;
			};
		};
		emit(c, &col, &pending, &brk);
		i += 1;
	};
	if (col > 0) {
		rt::println("");
	};
	return count;
};

fn read_line() []u8 = {
	let n = 0z;
	for (true) {
		const c = rt::getchar();
		if (c == ('\n': u8) || c == ('\r': u8)) {
			break;
		};
		if (c == 8 || c == 127) {
			if (n > 0) {
				n -= 1;
				rt::print("\b \b");
			};
			continue;
		};
		if (n + 1 < len(linebuf) && c >= (' ': u8) && c < 0x7F) {
			linebuf[n] = c;
			n += 1;
			rt::putc(c);
		};
	};
	rt::println("");
	return linebuf[..n];
};

fn set_from_href(href: []u8, host: []u8, hlen: *size, port: *u64,
		path: []u8, plen: *size) bool = {
	const pfx = "http://";
	if (lib::has_prefix(href, *(&pfx: *[]u8))) {
		return parse_url(href, host, hlen, port, path, plen);
	};
	if (len(href) > 0 && href[0] == ('/': u8)) {
		let end = len(href);
		for (let i = 0z; i < len(href); i += 1) {
			if (href[i] == ('#': u8)) {
				end = i;
				break;
			};
		};
		*plen = normalize(href[..end], path);
		return *hlen > 0;
	};
	// Relative to the current directory.
	let tmp: [512]u8 = [0...];
	let tl = 0z;
	let slash = 0z;
	for (let i = 0z; i < *plen; i += 1) {
		if (path[i] == ('/': u8)) {
			slash = i;
		};
	};
	for (let i = 0z; i <= slash; i += 1) {
		tmp[tl] = path[i];
		tl += 1;
	};
	for (let i = 0z; i < len(href) && href[i] != ('#': u8); i += 1) {
		tmp[tl] = href[i];
		tl += 1;
	};
	*plen = normalize(tmp[..tl], path);
	return *hlen > 0;
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const argb = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(argb, &words);
	let host: [256]u8 = [0...];
	let path: [256]u8 = [0...];
	let hlen = 0z;
	let plen = 0z;
	let port: u64 = 80;
	if (n < 1 || !parse_url(words[0], host[..], &hlen, &port, path[..], &plen)) {
		rt::println("usage: www <url>");
		rt::exit_with(1);
	};
	let win = rt::page_alloc(16);
	if (win == 0) {
		rt::println("www: out of memory");
		rt::exit_with(1);
	};
	const buf = (win: *[65536]u8)[..];
	for (let iter = 0; iter < 50; iter += 1) {
		rt::print("http://");
		rt::write(host[..hlen]);
		if (port != 80) {
			rt::print(":");
			rt::printnum(port);
		};
		rt::write(path[..plen]);
		rt::println("");
		const total = lib::http_get(host[..hlen], port, path[..plen], buf[..]);
		if (total == 0) {
			rt::println("www: cannot fetch that page");
			rt::exit_with(1);
		};
		const nlinks = print_page(buf[..total]);
		if (nlinks > 0) {
			rt::println("-- links --");
			for (let i = 0z; i < nlinks; i += 1) {
				rt::print("[");
				rt::printnum((i + 1): u64);
				rt::print("] ");
				rt::write(linkbuf[i][..linklens[i]]);
				rt::println("");
			};
		};
		rt::print("link> ");
		const line = read_line();
		if (len(line) == 0
				|| lib::str_eq(line, *(&"q": *[]u8))
				|| lib::str_eq(line, *(&"quit": *[]u8))) {
			break;
		};
		let pick: u64 = 0;
		let used = lib::number(line, &pick);
		if (used == len(line) && pick >= 1 && pick <= nlinks: u64) {
			const href = linkbuf[pick - 1][..linklens[pick - 1]];
			if (!set_from_href(href, host[..], &hlen, &port,
					path[..], &plen)) {
				rt::println("www: bad link");
			};
			continue;
		};
		const pfx = "http://";
		if (lib::has_prefix(line, *(&pfx: *[]u8))
				|| (len(line) > 0 && line[0] == ('/': u8))) {
			if (!set_from_href(line, host[..], &hlen, &port,
					path[..], &plen)) {
				rt::println("www: bad address");
			};
			continue;
		};
		rt::println("www: type a link number, an address, or q");
	};
};
