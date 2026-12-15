use lib;
use rt;

// Sets a file's size: -s 100 (plain bytes, or K and M at the end).
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let want: u64 = 0;
	let have_size = false;
	let path: []u8 = words[0][0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-s": *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: truncate -s <size> <path>");
				rt::exit_with(1);
			};
			i += 1;
			let sw = words[i];
			let mult: u64 = 1;
			if (len(sw) > 0 && sw[len(sw) - 1] == ('K': u8)) {
				mult = 1024;
				sw = sw[..len(sw) - 1];
			} else if (len(sw) > 0 && sw[len(sw) - 1] == ('M': u8)) {
				mult = 1024 * 1024;
				sw = sw[..len(sw) - 1];
			};
			let v: u64 = 0;
			if (lib::number(sw, &v) == 0) {
				rt::println("truncate: bad size");
				rt::exit_with(1);
			};
			want = v * mult;
			have_size = true;
		} else if (!have) {
			path = w;
			have = true;
		};
	};
	if (!have_size || !have) {
		rt::println("usage: truncate -s <size> <path>");
		rt::exit_with(1);
	};
	const ps = *(&path: *str);
	if (!rt::exists(ps) || rt::isdir(ps)) {
		rt::print("truncate: cannot open ");
		rt::println(ps);
		rt::exit_with(1);
	};
	const cur = rt::filesize(ps);
	if (want == cur) {
		return;
	};
	if (want < cur) {
		if (want > 65536) {
			rt::println("truncate: file too large to shrink here");
			rt::exit_with(1);
		};
		const window = rt::page_alloc(16);
		const buf = (window: *[65536]u8)[..];
		const k = rt::readfile(ps, buf[..]);
		const keep = if ((want: size) < k) want: size else k;
		_ = rt::writefile(ps, buf[..keep]);
		return;
	};
	const zwin = rt::page_alloc(1);
	const zeros = (zwin: *[4096]u8)[..];
	let left = want - cur;
	for (left > 0) {
		const chunk = if (left < (len(zeros): u64)) left: size else len(zeros);
		_ = rt::appendto(ps, zeros[..chunk]);
		left -= chunk;
	};
};
