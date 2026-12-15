use lib;
use rt;

// Prints a format with replacements. %s is a word, %d and %u are decimal
// numbers, %x is hex, %c is one character and %% is a literal percent. A
// width pads the result, '-' pads on the right instead of the left and a
// leading 0 pads numbers with zeros. The format is used again and again
// while there are still arguments to consume.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 1) {
		rt::println("usage: printf <format> [args...]");
		rt::exit_with(1);
	};
	const fmt = words[0];
	let argi = 0z; // arguments consumed so far, not counting the format
	for (true) {
		let had_conv = false;
		let i = 0z;
		for (i < len(fmt)) {
			const c = fmt[i];
			if (c == ('\\': u8)) {
				if (i + 1 < len(fmt)) {
					put_escape(fmt[i + 1]);
					i += 2;
				} else {
					rt::putc('\\');
					i += 1;
				};
				continue;
			};
			if (c != ('%': u8)) {
				rt::putc(c);
				i += 1;
				continue;
			};
			i += 1;
			let left = false;
			let zero = false;
			for (i < len(fmt) && (fmt[i] == ('-': u8) || fmt[i] == ('0': u8))) {
				if (fmt[i] == ('-': u8)) {
					left = true;
				} else {
					zero = true;
				};
				i += 1;
			};
			let width: u64 = 0;
			for (i < len(fmt) && fmt[i] >= ('0': u8) && fmt[i] <= ('9': u8)) {
				width = width * 10 + ((fmt[i] - ('0': u8)): u64);
				i += 1;
			};
			if (i >= len(fmt)) {
				rt::putc('%');
				break;
			};
			const conv = fmt[i];
			i += 1;
			if (conv == ('%': u8)) {
				rt::putc('%');
				continue;
			};
			had_conv = true;
			let arg: []u8 = fmt[0..0];
			if (argi + 1 < n) {
				arg = words[argi + 1];
				argi += 1;
			};
			if (conv == ('s': u8)) {
				print_padded(arg, width, left);
			} else if (conv == ('d': u8)) {
				let neg = false;
				let mag: u64 = 0;
				parse_signed(arg, &neg, &mag);
				if (mag == 0) {
					neg = false;
				};
				print_num(mag, 10, neg, width, left, zero);
			} else if (conv == ('u': u8)) {
				let neg = false;
				let mag: u64 = 0;
				parse_signed(arg, &neg, &mag);
				if (neg) {
					mag = 0 - mag;
					neg = false;
				};
				print_num(mag, 10, false, width, left, zero);
			} else if (conv == ('x': u8)) {
				let neg = false;
				let mag: u64 = 0;
				parse_signed(arg, &neg, &mag);
				if (neg) {
					mag = 0 - mag;
				};
				print_num(mag, 16, false, width, left, zero);
			} else if (conv == ('c': u8)) {
				let ch = (0: u8);
				if (len(arg) > 0) {
					ch = arg[0];
				};
				print_char(ch, width, left);
			} else {
				// An unknown conversion is printed as written.
				rt::putc('%');
				rt::putc(conv);
			};
		};
		if (!had_conv || argi + 1 >= n) {
			break;
		};
	};
};

fn put_escape(e: u8) void = {
	if (e == ('n': u8)) {
		rt::putc('\n');
	} else if (e == ('t': u8)) {
		rt::putc('\t');
	} else if (e == ('r': u8)) {
		rt::putc('\r');
	} else {
		// \\, \" and everything else just print the character itself.
		rt::putc(e);
	};
};

fn parse_signed(s: []u8, neg: *bool, mag: *u64) void = {
	let start = 0z;
	*neg = false;
	if (len(s) > 0 && (s[0] == ('-': u8) || s[0] == ('+': u8))) {
		*neg = s[0] == ('-': u8);
		start = 1;
	};
	let v: u64 = 0;
	if (lib::number(s[start..], &v) == 0) {
		*neg = false;
		v = 0;
	};
	*mag = v;
};

fn ndigits(v: u64, base: u64) u64 = {
	if (v == 0) {
		return 1;
	};
	let c: u64 = 0;
	let x = v;
	for (x > 0) {
		c += 1;
		x /= base;
	};
	return c;
};

// Prints a number with sign and padding. Zero padding goes after the sign,
// which is what makes %05d of -3 come out as -0003.
fn print_num(v: u64, base: u64, neg: bool, width: u64, left: bool, zero: bool) void = {
	let total = ndigits(v, base);
	if (neg) {
		total += 1;
	};
	let pad: u64 = 0;
	if (width > total) {
		pad = width - total;
	};
	if (!left && !zero) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc(' ');
		};
	};
	if (neg) {
		rt::putc('-');
	};
	if (!left && zero) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc('0');
		};
	};
	let tmp: [32]u8 = [0...];
	let k = len(tmp);
	if (v == 0) {
		k -= 1;
		tmp[k] = ('0': u8);
	} else {
		let x = v;
		for (x > 0) {
			const d = (x % base): u8;
			k -= 1;
			tmp[k] = if (d < 10) ('0': u8) + d else ('a': u8) + (d - 10);
			x /= base;
		};
	};
	rt::write(tmp[k..]);
	if (left) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc(' ');
		};
	};
};

fn print_padded(s: []u8, width: u64, left: bool) void = {
	let pad: u64 = 0;
	if (width > len(s): u64) {
		pad = width - len(s): u64;
	};
	if (!left) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc(' ');
		};
	};
	rt::write(s);
	if (left) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc(' ');
		};
	};
};

fn print_char(ch: u8, width: u64, left: bool) void = {
	let pad: u64 = 0;
	if (width > 1) {
		pad = width - 1;
	};
	if (!left) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc(' ');
		};
	};
	rt::putc(ch);
	if (left) {
		for (let i: u64 = 0; i < pad; i += 1) {
			rt::putc(' ');
		};
	};
};
