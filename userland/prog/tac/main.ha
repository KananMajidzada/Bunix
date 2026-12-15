use lib;
use posix;
use rt;

// Prints the lines of a file in reverse order.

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
	let path: []u8 = words[0][0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		if (!have) {
			path = words[i];
			have = true;
		};
	};
	if (have && !rt::exists(*(&path: *str))) {
		rt::print("tac: cannot read ");
		rt::println(*(&path: *str));
		rt::exit_with(1);
	};
	const window = rt::page_alloc(16);
	const buf = (window: *[65536]u8)[..];
	const flen = slurp(path, have, buf);
	const sp = rt::page_alloc(2);
	const starts = (sp: *[8192]size)[..];
	let nlines = 0z;
	let start = 0z;
	for (let i = 0z; i < flen; i += 1) {
		if (buf[i] == ('\n': u8)) {
			if (nlines < len(starts)) {
				starts[nlines] = start;
			};
			nlines += 1;
			start = i + 1;
		};
	};
	let tail = false;
	if (start < flen) {
		if (nlines < len(starts)) {
			starts[nlines] = start;
		};
		nlines += 1;
	} else if (flen > 0) {
		tail = true;
	};
	let k = nlines;
	for (k > 0) {
		k -= 1;
		const s = starts[k];
		let e = s;
		for (e < flen && buf[e] != ('\n': u8)) {
			e += 1;
		};
		rt::write(buf[s..e]);
		if (k + 1 < nlines || tail) {
			rt::println("");
		};
	};
};
