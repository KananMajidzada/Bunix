use lib;
use rt;

// File checksum and byte count. Rotating sum.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n < 1) {
		rt::println("usage: cksum <path>");
		return;
	};
	const word = words[0];
	const path = *(&word: *str);
	if (!rt::exists(path) || rt::isdir(path)) {
		rt::println("cksum: cannot read file");
		return;
	};
	let buf: [4096]u8 = [0...];
	let off: u64 = 0;
	let sum: u64 = 0;
	const expected = rt::filesize(path);
	for (true) {
		const got = rt::readat(path, off, buf[..]);
		if (got == 0) {
			break;
		};
		for (let i = 0z; i < got; i += 1) {
			sum = ((sum << 1) | (sum >> 15)) & 0xFFFF;
			sum = (sum + (buf[i]: u64)) & 0xFFFF;
		};
		off += got: u64;
	};
	if (expected != 0 && off != expected) {
		rt::println("cksum: incomplete read");
		return;
	};
	rt::printnum(sum);
	rt::print(" ");
	rt::printnum(off);
	rt::print(" ");
	rt::println(path);
};
