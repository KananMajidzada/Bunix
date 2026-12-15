use lib;
use rt;

// Runs a command over and over, clearing the screen each time, until
// Ctrl-C is pressed between runs. The delay between runs is -n seconds
// (fractions are allowed) and defaults to two seconds.
let cmdbuf: [1024]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let interval: u64 = 2000;
	let ci = 0z;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-n": *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: watch [-n seconds] <command>...");
				rt::exit_with(1);
			};
			interval = millis_of(words[i + 1]);
			ci = i + 2;
			break;
		};
		if (len(w) > 2 && w[0] == ('-': u8) && w[1] == ('n': u8)) {
			interval = millis_of(w[2..]);
			ci = i + 1;
			break;
		};
		// The first word that is not -n starts the command.
		ci = i;
		break;
	};
	let vlen = 0z;
	for (let i = ci; i < n; i += 1) {
		if (i > ci && vlen + 1 < len(cmdbuf)) {
			cmdbuf[vlen] = (' ': u8);
			vlen += 1;
		};
		for (let j = 0z; j < len(words[i]) && vlen < len(cmdbuf); j += 1) {
			cmdbuf[vlen] = words[i][j];
			vlen += 1;
		};
	};
	if (vlen == 0) {
		rt::println("usage: watch [-n seconds] <command>...");
		rt::exit_with(1);
	};
	const clear: [6]u8 = [(0x1B: u8), ('[': u8), ('2': u8), ('J': u8),
		(0x1B: u8), ('[': u8)];
	// The 'H' home is sent as its own write below with the command output.
	for (true) {
		rt::write(clear[..]);
		rt::putc('H');
		const cmd = *(&cmdbuf[..vlen]: *str);
		const pid = rt::spawn_shared(cmd);
		if (pid == ~0u64) {
			rt::print("watch: cannot run ");
			rt::println(cmd);
			rt::exit_with(1);
		};
		for (rt::alive(pid)) {
			rt::cop();
		};
		rt::println("");
		// Sleep until the interval passes, watching for Ctrl-C. Both the
		// peeking and the consuming reads are checked because a serial
		// line may only answer to one of them.
		const t0 = rt::millis();
		for (rt::millis() - t0 < interval) {
			if (rt::peekchr() == (3: u8) || rt::readchr() == (3: u8)) {
				rt::exit_with(0);
			};
			rt::cop();
		};
	};
};

// Seconds written as a number, with an optional fraction, into millis.
fn millis_of(s: []u8) u64 = {
	let whole: u64 = 0;
	let used = lib::number(s, &whole);
	let ms = whole * 1000;
	if (used > 0 && used < len(s) && s[used] == ('.': u8)) {
		let frac: u64 = 0;
		let scale: u64 = 100;
		for (let i = used + 1; i < len(s); i += 1) {
			if (s[i] < ('0': u8) || s[i] > ('9': u8)) {
				break;
			};
			frac += ((s[i] - ('0': u8)): u64) * scale;
			scale /= 10;
		};
		ms += frac;
	};
	return ms;
};
