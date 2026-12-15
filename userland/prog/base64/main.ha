use lib;
use posix;
use rt;

// Base64, the way mail does it: -d decodes, lines wrap at 76.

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

const ALPHA: [64]u8 = [
	'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P',
	'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 'a', 'b', 'c', 'd', 'e', 'f',
	'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v',
	'w', 'x', 'y', 'z', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '+', '/',
];

fn valof(c: u8) int = {
	for (let i = 0z; i < 64; i += 1) {
		if (ALPHA[i] == c) {
			return i: int;
		};
	};
	if (c == ('=': u8)) {
		return -2;
	};
	return -1;
};

fn encode(buf: []u8, flen: size) void = {
	let col = 0z;
	let i = 0z;
	for (i < flen) {
		const rem = flen - i;
		let v: u32 = (buf[i]: u32) << 16;
		if (rem > 1) {
			v |= (buf[i + 1]: u32) << 8;
		};
		if (rem > 2) {
			v |= buf[i + 2]: u32;
		};
		const ch: [4]u8 = [
			ALPHA[(v >> 18) & 63],
			ALPHA[(v >> 12) & 63],
			if (rem > 1) ALPHA[(v >> 6) & 63] else ('=': u8),
			if (rem > 2) ALPHA[v & 63] else ('=': u8),
		];
		for (let j = 0z; j < 4; j += 1) {
			rt::putc(ch[j]);
			col += 1;
			if (col >= 76) {
				rt::println("");
				col = 0;
			};
		};
		i += 3;
	};
	if (col > 0) {
		rt::println("");
	};
};

fn decode(buf: []u8, flen: size) void = {
	let acc: [4]int = [0, 0, 0, 0];
	let na = 0z;
	let pads = 0z;
	for (let i = 0z; i < flen; i += 1) {
		const v = valof(buf[i]);
		if (v == -1) {
			continue;
		};
		if (v == -2) {
			pads += 1;
			continue;
		};
		if (na > 0 && pads > 0) {
			rt::println("base64: data after padding");
			rt::exit_with(1);
		};
		acc[na] = v;
		na += 1;
		if (na == 4) {
			const out: [3]u8 = [
				((acc[0] << 2) | (acc[1] >> 4)): u8,
				((acc[1] << 4) | (acc[2] >> 2)): u8,
				((acc[2] << 6) | acc[3]): u8,
			];
			for (let j = 0z; j < 3; j += 1) {
				rt::putc(out[j]);
			};
			na = 0;
		};
	};
	if (na == 1) {
		rt::println("base64: truncated input");
		rt::exit_with(1);
	};
	if (na > 0) {
		// Bytes left over because padding cut the last group short; the
		// low bits came from '=' slots, so emit what the values say.
		const o1 = ((acc[0] << 2) | (acc[1] >> 4)): u8;
		rt::putc(o1);
		if (na == 3) {
			const o2 = ((acc[1] << 4) | (acc[2] >> 2)): u8;
			rt::putc(o2);
		};
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let dec = false;
	let path: []u8 = words[0][0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-d": *[]u8))) {
			dec = true;
		} else if (!have) {
			path = w;
			have = true;
		};
	};
	if (have && !rt::exists(*(&path: *str))) {
		rt::print("base64: cannot read ");
		rt::println(*(&path: *str));
		rt::exit_with(1);
	};
	const window = rt::page_alloc(16);
	const buf = (window: *[65536]u8)[..];
	const flen = slurp(path, have, buf);
	if (dec) {
		decode(buf, flen);
	} else {
		encode(buf, flen);
	};
};
