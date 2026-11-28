use lib;
use rt;

const N_FLAG: str = "-n";

// Prints the last lines of a file. By default ten of them.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let count: u64 = 10;
	let path: []u8 = words[0][0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		// The number of lines can be put right after the dash.
		if (len(w) > 1 && w[0] == ('-': u8)
				&& w[1] >= ('0': u8) && w[1] <= ('9': u8)) {
			let v: u64 = 0;
			if (lib::number(w[1..], &v) > 0) {
				count = v;
				continue;
			};
		};
		if (lib::str_eq(w, *(&N_FLAG: *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: tail [-n count] <path>");
				return;
			};
			i += 1;
			let v: u64 = 0;
			if (lib::number(words[i], &v) == 0) {
				rt::println("tail: not a number");
				return;
			};
			count = v;
			continue;
		};
		if (!have) {
			path = w;
			have = true;
		};
	};
	if (!have) {
		rt::println("usage: tail [-n count] <path>");
		return;
	};
	const src = *(&path: *str);
	if (!rt::exists(src) || rt::isdir(src)) {
		rt::println("tail: cannot read file");
		return;
	};
	if (count == 0) {
		return;
	};
	let buf: [4096]u8 = [0...];
	let end = rt::filesize(src);
	// Generated files can report a size of zero.
	if (end == 0) {
		for (true) {
			const got = rt::readat(src, end, buf[..]);
			if (got == 0) {
				break;
			};
			end += got: u64;
		};
	};
	let pos = end;
	let start: u64 = 0;
	let left = count;
	for (pos > 0 && left > 0) {
		const n = if (pos > 4096) 4096z else pos: size;
		const base = pos - (n: u64);
		if (rt::readat(src, base, buf[..n]) != n) {
			rt::println("tail: incomplete read");
			return;
		};
		let i = n;
		for (i > 0 && left > 0) {
			i -= 1;
			const at = base + (i: u64);
			if (buf[i] == ('\n': u8) && at != end - 1) {
				left -= 1;
				if (left == 0) {
					start = at + 1;
				};
			};
		};
		pos = base;
	};
	for (start < end) {
		const remain = end - start;
		const n = if (remain > 4096) 4096z else remain: size;
		if (rt::readat(src, start, buf[..n]) != n) {
			rt::println("tail: incomplete read");
			return;
		};
		rt::write(buf[..n]);
		start += n: u64;
	};
};
