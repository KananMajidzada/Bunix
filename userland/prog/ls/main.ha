use lib;
use rt;

// Lists the entries of a directory. With -l each entry is shown with what it
// is and how big it is, and with -R the directories are looked into as well.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let long = false;
	let all = false;
	let deep = false;
	let rev = false;
	let paths: [lib::MAXWORDS][]u8 = [[]...];
	let npath = 0z;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (len(w) > 1 && w[0] == ('-': u8)) {
			// The flags come before the names of the files, and more
			// than one of them can be in the same word.
			let ok = true;
			for (let j = 1z; j < len(w); j += 1) {
				if (w[j] == ('l': u8)) {
					long = true;
				} else if (w[j] == ('a': u8)) {
					all = true;
				} else if (w[j] == ('R': u8)) {
					deep = true;
				} else if (w[j] == ('r': u8)) {
					rev = true;
				} else {
					ok = false;
				};
			};
			if (ok) {
				continue;
			};
		};
		if (npath < lib::MAXWORDS) {
			paths[npath] = w;
			npath += 1;
		};
	};
	if (npath == 0) {
		// With no path named, the directory the program is in is the one
		// that is listed.
		const here = rt::getcwd();
		paths[0] = *(&here: *[]u8);
		npath = 1;
	};
	for (let i = 0z; i < npath; i += 1) {
		list(paths[i], long, npath > 1, deep, rev);
	};
	rt::exit();
};

let fullbuf: [512]u8 = [0...];

// A path made of a directory and a name in it.
fn join(dir: []u8, name: []u8) []u8 = {
	let n = 0z;
	for (let i = 0z; i < len(dir) && n + 1 < len(fullbuf); i += 1) {
		fullbuf[n] = dir[i];
		n += 1;
	};
	if (n > 0 && fullbuf[n - 1] != ('/': u8) && n + 1 < len(fullbuf)) {
		fullbuf[n] = ('/': u8);
		n += 1;
	};
	for (let i = 0z; i < len(name) && n < len(fullbuf); i += 1) {
		fullbuf[n] = name[i];
		n += 1;
	};
	return fullbuf[..n];
};

// one entry, long form
fn show_long(dir: []u8, name: []u8) void = {
	const full = join(dir, name);
	let bytes: u64 = 0;
	let kind: u32 = 0;
	let mtime: u64 = 0;
	let mode: u32 = 0;
	_ = rt::statx(*(&full: *str), &bytes, &kind, &mtime, &mode);
	rt::write(name);
	for (let i = len(name); i < 24; i += 1) {
		rt::putc(' ');
	};
	if (kind != 0) {
		rt::print("dir ");
	} else {
		rt::print("    ");
	};
	rt::printnum(bytes);
	rt::print(" ");
	// mode string, then owner, then date
	rt::putc(if (kind != 0) ('d': u8) else ('-': u8));
	for (let b = 8; b >= 0; b -= 1) {
		const bit: u32 = 1 << (b: u32);
		const ch: u8 = if (b % 3 == 2) 'r': u8
		else if (b % 3 == 1) 'w': u8
		else 'x': u8;
		rt::putc(if ((mode & bit) != 0) ch else ('-': u8));
	};
	rt::print(" ");
	if ((mode >> 12) == 0) {
		rt::print("root");
	} else {
		rt::printnum((mode >> 12): u64);
	};
	rt::print(" ");
	show_date(mtime);
	rt::println("");
};

// ymd from epoch days
fn show_date(secs: u64) void = {
	const days = (secs / 86400): i64;
	let z = days + 719468;
	const era = z / 146097;
	const doe = z - era * 146097;
	const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
	let y = yoe + era * 400;
	const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
	const mp = (5 * doy + 2) / 153;
	const d = doy - (153 * mp + 2) / 5 + 1;
	const m = if (mp < 10) mp + 3 else mp - 9;
	if (m <= 2) {
		y += 1;
	};
	print_pad(y: u64, 4);
	rt::putc('-': u8);
	print_pad(m: u64, 2);
	rt::putc('-': u8);
	print_pad(d: u64, 2);
};

fn print_pad(v: u64, width: size) void = {
	let buf: [20]u8 = [0...];
	let i = len(buf);
	let n = v;
	if (n == 0) {
		i -= 1;
		buf[i] = '0': u8;
	};
	for (n > 0) {
		i -= 1;
		buf[i] = ((n % 10): u8) + ('0': u8);
		n /= 10;
	};
	for (let k = len(buf) - i; k < width; k += 1) {
		rt::putc('0': u8);
	};
	rt::write(buf[i..]);
};

// A file that is not in a directory, with its size.
fn show_file(path: []u8) void = {
	rt::write(path);
	for (let i = len(path); i < 24; i += 1) {
		rt::putc(' ');
	};
	rt::print("    ");
	rt::printnum(rt::filesize(*(&path: *str)));
	rt::println("");
};

// The names of a directory, one per line. A path that is not a directory is
// listed as itself, the way a listing of one file works. When there is more
// than one path, a directory says which one it is.
fn list(path: []u8, long: bool, many: bool, deep: bool, rev: bool) void = {
	if (!rt::isdir(*(&path: *str))) {
		if (!rt::exists(*(&path: *str))) {
			rt::print("ls: no such file: ");
			rt::println(*(&path: *str));
			return;
		};
		if (long) {
			show_file(path);
		} else {
			rt::write(path);
			rt::println("");
		};
		return;
	};
	if (many) {
		rt::write(path);
		rt::println(":");
	};
	let buf: [1024]u8 = [0...];
	const n = rt::readdir(*(&path: *str), buf[..]);
	if (n == 0) {
		rt::print("ls: nothing in ");
		rt::println(*(&path: *str));
		return;
	};
	let start = 0z;
	if (rev) {
		// Collect name strings in order, then output in reverse.
		let names: [lib::MAXWORDS][]u8 = [[]...];
		let nname = 0z;
		let curs = 0z;
		for (let i = 0z; i <= n; i += 1) {
			if (i == n || buf[i] == ('\n': u8)) {
				if (i > curs && nname < lib::MAXWORDS) {
					names[nname] = buf[curs..i];
					nname += 1;
				};
				curs = i + 1;
			};
		};
		// Output in reverse.
		for (let r = nname - 1; r >= 0; r -= 1) {
			if (r < nname) {
				if (long) {
					show_long(path, names[r]);
				} else {
					rt::write(names[r]);
					rt::println("");
				};
			};
		};
	} else {
		// Normal order.
		for (let i = 0z; i <= n; i += 1) {
			if (i == n || buf[i] == ('\n': u8)) {
				if (i > start) {
					const name = buf[start..i];
					if (long) {
						show_long(path, name);
					} else {
						rt::write(name);
						rt::println("");
					};
					if (deep) {
						descend(path, name, long, rev);
					};
				};
				start = i + 1;
			};
		};
	};
};

// Looks into a directory that is in a directory, when the listing is to be
// of everything below it. The path is put in a buffer of its own, because
// the buffer the name is joined in is used again by the listing below.
fn descend(dir: []u8, name: []u8, long: bool, rev: bool) void = {
	const full = join(dir, name);
	if (!rt::isdir(*(&full: *str))) {
		return;
	};
	let sub: [512]u8 = [0...];
	let n = 0z;
	for (let i = 0z; i < len(full) && n < len(sub); i += 1) {
		sub[n] = full[i];
		n += 1;
	};
	rt::write(sub[..n]);
	rt::println(":");
	list(sub[..n], long, false, true, rev);
};
