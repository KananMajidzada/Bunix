use lib;
use posix;
use rt;

// Wraps long lines at 80 columns (or -w n); breaks at a space if one fits.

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

fn emit_line(out: []u8, on: *size, s: []u8) void = {
	for (let i = 0z; i < len(s) && *on < len(out); i += 1) {
		out[*on] = s[i];
		*on += 1;
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let width: u64 = 80;
	let path: []u8 = words[0][0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-w": *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: fold [-w n] <path>");
				rt::exit_with(1);
			};
			i += 1;
			if (lib::number(words[i], &width) == 0 || width == 0) {
				rt::println("fold: bad width");
				rt::exit_with(1);
			};
		} else if (len(w) > 2 && w[0] == ('-': u8) && w[1] == ('w': u8)) {
			if (lib::number(w[2..], &width) == 0 || width == 0) {
				rt::println("fold: bad width");
				rt::exit_with(1);
			};
		} else if (!have) {
			path = w;
			have = true;
		};
	};
	if (have && !rt::exists(*(&path: *str))) {
		rt::print("fold: cannot read ");
		rt::println(*(&path: *str));
		rt::exit_with(1);
	};
	const window = rt::page_alloc(16);
	const buf = (window: *[65536]u8)[..];
	const flen = slurp(path, have, buf);
	const ow = rt::page_alloc(16);
	const out = (ow: *[65536]u8)[..];
	let on = 0z;
	let lstart = 0z;
	for (let i = 0z; i <= flen; i += 1) {
		if (i != flen && buf[i] != ('\n': u8)) {
			continue;
		};
		if (i == flen && lstart == flen) {
			break;
		};
		let rest = buf[lstart..i];
		let had_nl = i < flen;
		for ((len(rest): u64) > width) {
			const w = width: size;
			let cut = w;
			let sp = 0z;
			let seen_sp = false;
			for (let j = 0z; j < cut; j += 1) {
				if (rest[j] == (' ': u8)) {
					sp = j;
					seen_sp = true;
				};
			};
			if (seen_sp && sp > 0) {
				cut = sp;
				emit_line(out, &on, rest[..cut]);
				if (on < len(out)) {
					out[on] = ('\n': u8);
					on += 1;
				};
				rest = rest[sp + 1..];
			} else {
				emit_line(out, &on, rest[..cut]);
				if (on < len(out)) {
					out[on] = ('\n': u8);
					on += 1;
				};
				rest = rest[cut..];
			};
		};
		emit_line(out, &on, rest);
		if (had_nl && on < len(out)) {
			out[on] = ('\n': u8);
			on += 1;
		};
		lstart = i + 1;
	};
	rt::write(out[..on]);
};
