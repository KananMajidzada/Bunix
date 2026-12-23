use http;
use lib;
use rt;

// A tiny text browser: www <url> fetches the page, prints it without
// tags, lists its links, and follows the number typed at the prompt.

let linkbuf: [16][256]u8 = [[0...]...];
let linklens: [16]size = [0...];
let linebuf: [256]u8 = [0...];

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
	let i = 0z;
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

fn show(c: *http::conn, url: []u8, buf: []u8) size = {
	if (!http::open(c, url)) {
		rt::print("www: ");
		rt::println(c.error);
		return 0;
	};
	defer http::close(c);
	rt::write(c.url[..c.nurl]);
	rt::println("");
	if (c.status != 200) {
		rt::print("www: the server answered ");
		rt::printnum(c.status);
		rt::println("");
	};
	let total = 0z;
	for (total < len(buf)) {
		const n = http::read(c, buf[total..]);
		if (n < 0) {
			rt::print("www: ");
			rt::println(c.error);
		};
		if (n <= 0) {
			break;
		};
		total += n: size;
	};
	const nlinks = print_page(buf[..total]);
	if (total == len(buf)) {
		rt::println("www: the page is too long, the rest is missing");
	};
	return nlinks;
};

let page: http::conn = http::conn { sock = -1, ... };

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const argb = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(argb, &words);
	let url: [http::MAXURL]u8 = [0...];
	let nurl = 0z;
	if (n > 0) {
		nurl = http::typed(words[0], url[..]);
	};
	if (nurl == 0) {
		rt::println("usage: www <url>");
		rt::exit_with(1);
	};
	let win = rt::page_alloc(16);
	if (win == 0) {
		rt::println("www: out of memory");
		rt::exit_with(1);
	};
	const buf = (win: *[65536]u8)[..];
	let first = true;
	for (true) {
		const nlinks = show(&page, url[..nurl], buf);
		if (first && page.status == 0) {
			rt::println("www: cannot fetch that page");
			rt::exit_with(1);
		};
		first = false;
		if (page.nurl > 0) {
			nurl = page.nurl;
			url[..nurl] = page.url[..nurl];
		};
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
		nurl = choose(url[..], nurl, nlinks);
	};
};

fn choose(url: []u8, nurl: size, nlinks: size) size = {
	for (true) {
		rt::print("link> ");
		const line = read_line();
		if (len(line) == 0
				|| lib::str_eq(line, *(&"q": *[]u8))
				|| lib::str_eq(line, *(&"quit": *[]u8))) {
			rt::exit();
		};
		let pick: u64 = 0;
		let to = line;
		if (lib::number(line, &pick) == len(line)) {
			if (pick < 1 || pick > nlinks: u64) {
				rt::println("www: no such link");
				continue;
			};
			to = linkbuf[pick - 1][..linklens[pick - 1]];
		};
		let next: [http::MAXURL]u8 = [0...];
		const n = http::join(url[..nurl], to, next[..]);
		if (n > 0) {
			url[..n] = next[..n];
			return n;
		};
		rt::println("www: bad address");
	};
};
