use lib;
use posix;
use rt;

// Compares two files byte by byte. The first difference is reported by its
// 1-based position and is an error; files that agree say nothing at all.
let bufa: [4096]u8 = [0...];
let bufb: [4096]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 2) {
		rt::println("usage: cmp <file1> <file2>");
		rt::exit_with(1);
	};
	const fa = posix::open(*(&words[0]: *str), posix::O_RDONLY);
	if (fa < 0) {
		rt::print("cmp: cannot open ");
		rt::println(*(&words[0]: *str));
		rt::exit_with(1);
	};
	const fb = posix::open(*(&words[1]: *str), posix::O_RDONLY);
	if (fb < 0) {
		rt::print("cmp: cannot open ");
		rt::println(*(&words[1]: *str));
		rt::exit_with(1);
	};
	let pos: u64 = 0;
	for (true) {
		const na = posix::read(fa, bufa[..]);
		const nb = posix::read(fb, bufb[..]);
		let m = na;
		if (nb < m) {
			m = nb;
		};
		for (let i = 0z; i < m; i += 1) {
			if (bufa[i] != bufb[i]) {
				rt::print("files differ at byte ");
				rt::printnum(pos + (i: u64) + 1);
				rt::println("");
				rt::exit_with(1);
			};
		};
		if (na != nb) {
			// One file ran out first: the difference is the next byte.
			rt::print("files differ at byte ");
			rt::printnum(pos + (m: u64) + 1);
			rt::println("");
			rt::exit_with(1);
		};
		if (na == 0) {
			break;
		};
		pos += na: u64;
	};
	posix::close(fa);
	posix::close(fb);
};
