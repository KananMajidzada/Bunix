use lib;
use posix;
use rt;

// Takes an archive apart again, in the format pack writes: a "BPK1" magic
// line, then per file a name line, a size line and the raw bytes. Each
// file is written under the current directory, or under the directory
// given as the second argument, with parent directories made as needed for
// names that contain slashes. A name with a ".." piece is refused.
let buf: [65536]u8 = [0...];
let destbuf: [1024]u8 = [0...];
let chunk: [512]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 1) {
		rt::println("usage: unpack <archive> [dir]");
		rt::exit_with(1);
	};
	const fd = posix::open(*(&words[0]: *str), posix::O_RDONLY);
	if (fd < 0) {
		rt::print("unpack: cannot open ");
		rt::println(*(&words[0]: *str));
		rt::exit_with(1);
	};
	let flen = 0z;
	for (flen < len(buf)) {
		const k = posix::read(fd, buf[flen..]);
		if (k == 0) {
			break;
		};
		flen += k;
	};
	let toolarge = false;
	if (flen == len(buf)) {
		toolarge = posix::read(fd, chunk[..]) > 0;
	};
	posix::close(fd);
	if (toolarge) {
		rt::println("unpack: archive too large");
		rt::exit_with(1);
	};
	if (flen < 5 || !lib::str_eq(buf[..5], *(&"BPK1\n": *[]u8))) {
		rt::println("unpack: not a pack archive");
		rt::exit_with(1);
	};
	let dir: []u8 = buf[0..0];
	if (n >= 2) {
		dir = words[1];
	};
	let pos = 5z;
	let count = 0z;
	for (pos < flen) {
		let end = pos;
		for (end < flen && buf[end] != ('\n': u8)) {
			end += 1;
		};
		if (end >= flen) {
			bad();
		};
		const name = buf[pos..end];
		pos = end + 1;
		end = pos;
		for (end < flen && buf[end] != ('\n': u8)) {
			end += 1;
		};
		if (end >= flen) {
			bad();
		};
		let fsize: u64 = 0;
		if (lib::number(buf[pos..end], &fsize) == 0) {
			bad();
		};
		pos = end + 1;
		if (len(name) == 0 || has_dotdot(name)
				|| pos + (fsize: size) > flen) {
			bad();
		};
		const dest = build_dest(dir, name);
		make_parents(dest);
		const written = rt::writefile(*(&dest: *str),
			buf[pos..pos + (fsize: size)]);
		if (written != fsize: size) {
			rt::print("unpack: cannot write ");
			rt::println(*(&dest: *str));
			rt::exit_with(1);
		};
		pos += fsize: size;
		count += 1;
	};
	rt::print("unpacked ");
	rt::printnum(count: u64);
	rt::println(" files");
};

fn bad() never = {
	rt::println("unpack: corrupt archive");
	rt::exit_with(1);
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

// The directory (when given) joined to the entry name, in a scratch buffer.
fn build_dest(dir: []u8, name: []u8) []u8 = {
	let vlen = 0z;
	for (let i = 0z; i < len(dir) && vlen < len(destbuf); i += 1) {
		destbuf[vlen] = dir[i];
		vlen += 1;
	};
	if (vlen > 0 && vlen < len(destbuf)) {
		destbuf[vlen] = ('/': u8);
		vlen += 1;
	};
	for (let i = 0z; i < len(name) && vlen < len(destbuf); i += 1) {
		destbuf[vlen] = name[i];
		vlen += 1;
	};
	return destbuf[..vlen];
};

// Makes every directory above the destination that is not already there.
fn make_parents(dest: []u8) void = {
	for (let i = 1z; i < len(dest); i += 1) {
		if (dest[i] == ('/': u8)) {
			const pre = dest[..i];
			if (!rt::exists(*(&pre: *str))) {
				_ = rt::mkdir(*(&pre: *str));
			};
		};
	};
};
