use lib;
use posix;
use rt;

// Copies blocks from the input to the output. The operands are key=value
// words: if= and of= name the files, bs= the block size, and count=,
// skip= and seek= say how many blocks to copy and where to start in each
// file. Without if= the input is the keyboard and without of= the output
// goes to the screen.
let chunk: [8192]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let ifpath: []u8 = words[0][0..0];
	let ofpath: []u8 = words[0][0..0];
	let bs: u64 = 512;
	let count: u64 = 0;
	let skip: u64 = 0;
	let seek: u64 = 0;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		let eq = len(w);
		for (let j = 0z; j < len(w); j += 1) {
			if (w[j] == ('=': u8)) {
				eq = j;
				break;
			};
		};
		if (eq == len(w)) {
			continue;
		};
		const key = w[..eq];
		const val = w[eq + 1..];
		if (lib::str_eq(key, *(&"if": *[]u8))) {
			ifpath = val;
		} else if (lib::str_eq(key, *(&"of": *[]u8))) {
			ofpath = val;
		} else if (lib::str_eq(key, *(&"bs": *[]u8))) {
			bs = value_of(val);
		} else if (lib::str_eq(key, *(&"count": *[]u8))) {
			count = value_of(val);
		} else if (lib::str_eq(key, *(&"skip": *[]u8))) {
			skip = value_of(val);
		} else if (lib::str_eq(key, *(&"seek": *[]u8))) {
			seek = value_of(val);
		};
		// Unknown keys are ignored, so a stray conv= does no harm.
	};
	if (bs == 0) {
		rt::println("dd: bs cannot be zero");
		rt::exit_with(1);
	};
	let want = bs;
	if (want > len(chunk): u64) {
		want = len(chunk): u64;
	};
	let remaining = ~0u64;
	if (count != 0) {
		remaining = count * bs;
	};
	let total: u64 = 0;
	let outoff = seek * bs;
	if (len(ofpath) > 0 && !rt::exists(*(&ofpath: *str))) {
		// Make the output file exist even when nothing is copied, and
		// empty it before any seek offsets are applied.
		_ = rt::writefile(*(&ofpath: *str), chunk[..0]);
	};
	if (len(ifpath) > 0) {
		if (!rt::exists(*(&ifpath: *str))) {
			rt::print("dd: cannot open ");
			rt::println(*(&ifpath: *str));
			rt::exit_with(1);
		};
		let inoff = skip * bs;
		for (remaining > 0) {
			let step = want;
			if (step > remaining) {
				step = remaining;
			};
			const k = rt::readat(*(&ifpath: *str), inoff, chunk[..step: size]);
			if (k == 0) {
				break;
			};
			emit(ofpath, chunk[..k], &outoff);
			inoff += k: u64;
			remaining -= k: u64;
			total += k: u64;
		};
	} else {
		// The keyboard hands over one line per read, which is fine: the
		// bytes are copied in order either way.
		let toskip = skip * bs;
		for (true) {
			let step = want;
			if (step > remaining) {
				step = remaining;
			};
			if (step == 0) {
				break;
			};
			const k = posix::read(posix::STDIN, chunk[..step: size]);
			if (k == 0) {
				break;
			};
			let start = 0z;
			if (toskip > 0) {
				if (toskip >= k: u64) {
					toskip -= k: u64;
					continue;
				};
				start = toskip: size;
				toskip = 0;
			};
			emit(ofpath, chunk[start..k], &outoff);
			remaining -= (k - start): u64;
			total += (k - start): u64;
		};
	};
	rt::printnum(total);
	rt::print(" bytes copied\n");
};

fn value_of(val: []u8) u64 = {
	let v: u64 = 0;
	if (lib::number(val, &v) == 0) {
		rt::print("dd: not a number: ");
		rt::println(*(&val: *str));
		rt::exit_with(1);
	};
	return v;
};

// Writes one piece either to the output file at its offset, or to the
// screen when no output file was named.
fn emit(ofpath: []u8, data: []u8, outoff: *u64) void = {
	if (len(ofpath) > 0) {
		if (rt::writeat(*(&ofpath: *str), data, *outoff) != len(data)) {
			rt::print("dd: cannot write ");
			rt::println(*(&ofpath: *str));
			rt::exit_with(1);
		};
	} else {
		rt::write(data);
	};
	*outoff += len(data): u64;
};
