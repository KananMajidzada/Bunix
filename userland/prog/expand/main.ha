use lib;
use posix;
use rt;

// Turns tabs into spaces, eight columns to a stop (or -t n).

fn slurp(path: []u8, have: bool, buf: []u8) size = {
	if (have) {
		return rt::readfile(*(&path: *str), buf);
	};
	let n = 0z;
	for (n < len(buf)) {
		const k = posix::read(posix::STDIN, buf[n..]);
		if (k == 0) {
			break;
		};
		n += k;
	};
	return n;
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let width: u64 = 8;
	let path: []u8 = words[0][0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-t": *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: expand [-t n] <path>");
				rt::exit_with(1);
			};
			i += 1;
			if (lib::number(words[i], &width) == 0 || width == 0) {
				rt::println("expand: bad width");
				rt::exit_with(1);
			};
		} else if (len(w) > 2 && w[0] == ('-': u8) && w[1] == ('t': u8)) {
			if (lib::number(w[2..], &width) == 0 || width == 0) {
				rt::println("expand: bad width");
				rt::exit_with(1);
			};
		} else if (!have) {
			path = w;
			have = true;
		};
	};
	if (have && !rt::exists(*(&path: *str))) {
		rt::print("expand: cannot read ");
		rt::println(*(&path: *str));
		rt::exit_with(1);
	};
	const window = rt::page_alloc(16);
	const buf = (window: *[65536]u8)[..];
	const flen = slurp(path, have, buf);
	const ow = rt::page_alloc(16);
	const out = (ow: *[65536]u8)[..];
	let on = 0z;
	let col: u64 = 0;
	for (let i = 0z; i < flen; i += 1) {
		const c = buf[i];
		if (c == ('\t': u8)) {
			let spaces = width - (col % width);
			for (let s = 0u64; s < spaces && on < len(out); s += 1) {
				out[on] = (' ': u8);
				on += 1;
				col += 1;
			};
		} else {
			if (on < len(out)) {
				out[on] = c;
				on += 1;
			};
			if (c == ('\n': u8)) {
				col = 0;
			} else {
				col += 1;
			};
		};
	};
	rt::write(out[..on]);
};
