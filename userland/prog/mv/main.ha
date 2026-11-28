use lib;
use rt;

type slicehdr = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

// Moves a file. The new name may be another name in the same directory, or
// a path in another one. A move is a copy and then a removal, since the
// filesystem has no way to rename a thing in one step.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n < 2) {
		rt::println("usage: mv <from> <to>");
		return;
	};
	const from = words[0];
	const to = words[1];
	if (!rt::exists(*(&from: *str))) {
		rt::print("mv: no such file: ");
		rt::println(*(&from: *str));
		return;
	};
	const src = *(&from: *str);
	const dst = *(&to: *str);
	if (rt::samefile(src, dst)) {
		return;
	};
	if (rt::isdir(src) || rt::isdir(dst)) {
		rt::println("mv: expected regular files");
		return;
	};
	const expected = rt::filesize(src): size;
	const cap = if (expected == 0) 1z else expected;
	const window = rt::page_alloc(((cap - 1) / 4096 + 1): u64);
	if (window == 0) {
		rt::println("mv: out of memory");
		return;
	};
	const h = slicehdr { data = window, length = cap, capacity = cap };
	const buf = *(&h: *[]u8);
	const flen = rt::readfile(src, buf);
	if (flen != expected) {
		rt::print("mv: cannot read ");
		rt::println(*(&from: *str));
		return;
	};
	// The file is written where it is going, and the old one goes away.
	if (!rt::exists(dst) && !rt::create(dst)) {
		rt::println("mv: cannot create destination");
		return;
	};
	const wrote = rt::writefile(dst, buf[..flen]);
	if (wrote != flen || rt::filesize(dst) != (flen: u64)) {
		rt::print("mv: cannot write ");
		rt::println(*(&to: *str));
		return;
	};
	if (!rt::remove(*(&from: *str))) {
		rt::print("mv: cannot remove ");
		rt::println(*(&from: *str));
		return;
	};
	rt::print("moved ");
	rt::printnum(flen: u64);
	rt::print(" bytes to ");
	rt::println(*(&to: *str));
};
