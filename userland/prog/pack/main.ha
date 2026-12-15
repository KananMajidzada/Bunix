use lib;
use posix;
use rt;

// Puts files into one archive. The format is a magic line, then for each
// file its name, its size in decimal, and its raw bytes, each of the first
// two ended by a newline. A name is stored as given, minus any leading
// slashes, and a name with a ".." piece is refused. The output goes through
// the Posix layer, which buffers a whole write in memory, so an archive
// past about sixty thousand bytes is refused rather than truncated.
let chunk: [4096]u8 = [0...];
let inbuf: [60000]u8 = [0...];
let nfiles = 0z;

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 2) {
		rt::println("usage: pack <out.bpk> <file>...");
		rt::exit_with(1);
	};
	const outfd = posix::open(*(&words[0]: *str),
		posix::O_WRONLY | posix::O_CREAT);
	if (outfd < 0) {
		rt::print("pack: cannot create ");
		rt::println(*(&words[0]: *str));
		rt::exit_with(1);
	};
	let total: u64 = 0;
	put(outfd, *(&"BPK1\n": *[]u8));
	total += 5;
	for (let i = 1z; i < n; i += 1) {
		let name = words[i];
		for (len(name) > 0 && name[0] == ('/': u8)) {
			name = name[1..];
		};
		if (len(name) == 0 || has_dotdot(name)) {
			rt::print("pack: bad file name: ");
			rt::println(*(&words[i]: *str));
			posix::close(outfd);
			rt::exit_with(1);
		};
		// The file is read whole so its true size is known before
		// anything is written for it; a pipe reports no size at all.
		const infd = posix::open(*(&words[i]: *str), posix::O_RDONLY);
		if (infd < 0) {
			rt::print("pack: cannot open ");
			rt::println(*(&words[i]: *str));
			posix::close(outfd);
			rt::exit_with(1);
		};
		let flen = 0z;
		for (flen < len(inbuf)) {
			const k = posix::read(infd, inbuf[flen..]);
			if (k == 0) {
				break;
			};
			flen += k;
		};
		let extra = false;
		if (flen == len(inbuf)) {
			extra = posix::read(infd, chunk[..]) > 0;
		};
		posix::close(infd);
		if (extra) {
			rt::println("pack: archive too large");
			posix::close(outfd);
			rt::exit_with(1);
		};
		let hdrlen = len(name): u64 + 1 + ndigits(flen: u64) + 1;
		if (total + hdrlen + (flen: u64) > 60000) {
			rt::println("pack: archive too large");
			posix::close(outfd);
			rt::exit_with(1);
		};
		put(outfd, name);
		put(outfd, *(&"\n": *[]u8));
		put(outfd, digits_of(flen: u64));
		put(outfd, *(&"\n": *[]u8));
		put(outfd, inbuf[..flen]);
		total += hdrlen + flen: u64;
		nfiles += 1;
	};
	posix::close(outfd);
	rt::print("packed ");
	rt::printnum(nfiles: u64);
	rt::println(" files");
};

fn put(fd: int, data: []u8) void = {
	_ = posix::write(fd, data);
};

fn has_dotdot(name: []u8) bool = {
	let i = 0z;
	for (i <= len(name)) {
		let j = i;
		for (j < len(name) && name[j] != ('/': u8)) {
			j += 1;
		};
		if (lib::str_eq(name[i..j], *(&"..": *[]u8))) {
			return true;
		};
		if (j >= len(name)) {
			break;
		};
		i = j + 1;
	};
	return false;
};

fn ndigits(v: u64) u64 = {
	if (v == 0) {
		return 1;
	};
	let c: u64 = 0;
	let x = v;
	for (x > 0) {
		c += 1;
		x /= 10;
	};
	return c;
};

let digitbuf: [24]u8 = [0...];

// The decimal digits of a number, in a scratch buffer. Only used at once
// to write a header, so sharing the buffer is safe.
fn digits_of(v: u64) []u8 = {
	let k = len(digitbuf);
	if (v == 0) {
		k -= 1;
		digitbuf[k] = ('0': u8);
	} else {
		let x = v;
		for (x > 0) {
			k -= 1;
			digitbuf[k] = ('0': u8) + (x % 10): u8;
			x /= 10;
		};
	};
	return digitbuf[k..];
};
