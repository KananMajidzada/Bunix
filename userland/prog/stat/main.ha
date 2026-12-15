use lib;
use rt;

// says what a path is
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n < 1) {
		rt::println("usage: stat <path>");
		return;
	};
	for (let i = 0z; i < n; i += 1) {
		const path = words[i];
		let bytes: u64 = 0;
		let kind: u32 = 0;
		let mtime: u64 = 0;
		let mode: u32 = 0;
		if (!rt::statx(*(&path: *str), &bytes, &kind, &mtime, &mode)) {
			rt::print("stat: no such file: ");
			rt::println(*(&path: *str));
			continue;
		};
		rt::print("  file: ");
		rt::println(*(&path: *str));
		rt::print("  type: ");
		rt::println(if (kind != 0) "directory" else "file");
		rt::print("  size: ");
		rt::printnum(bytes);
		rt::println("");
		rt::print("  mode: 0");
		print_oct(mode & 0xFFF);
		rt::print(" owner: ");
		if ((mode >> 12) == 0) {
			rt::println("root");
		} else {
			rt::printnum((mode >> 12): u64);
			rt::println("");
		};
		rt::print("  modified: ");
		show_time(mtime);
		rt::println("");
	};
};

fn print_oct(v: u32) void = {
	if (v == 0) {
		rt::putc('0': u8);
		return;
	};
	let buf: [4]u8 = [0...];
	let i = len(buf);
	let n = v;
	for (n > 0) {
		i -= 1;
		buf[i] = ((n % 8): u8) + ('0': u8);
		n /= 8;
	};
	rt::write(buf[i..]);
};

// epoch seconds -> "2026-12-14 12:03:04"
fn show_time(secs: u64) void = {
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
	rt::putc(' ': u8);
	let rem = secs % 86400;
	print_pad(rem / 3600, 2);
	rt::putc(':': u8);
	print_pad((rem / 60) % 60, 2);
	rt::putc(':': u8);
	print_pad(rem % 60, 2);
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
