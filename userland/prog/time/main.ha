use lib;
use rt;

// Runs a command and says how long it took. The words after "time" are
// joined back into one command line, since a spawned program takes a
// single string. The exit status of the command becomes ours.
let cmdbuf: [1024]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 1) {
		rt::println("usage: time <command> [args...]");
		rt::exit_with(1);
	};
	let clen = join(words, 0, n);
	const cmd = *(&cmdbuf[..clen]: *str);
	if (clen == 0) {
		rt::println("usage: time <command> [args...]");
		rt::exit_with(1);
	};
	const t0 = rt::millis();
	const pid = rt::spawn_shared(cmd);
	if (pid == ~0u64) {
		rt::print("time: cannot run ");
		rt::println(cmd);
		rt::exit_with(1);
	};
	for (rt::alive(pid)) {
		rt::cop();
	};
	let st = rt::status(pid);
	if (st == ~0u64) {
		st = 0;
	};
	const dt = rt::millis() - t0;
	rt::print("time: real ");
	rt::printnum(dt / 1000);
	rt::putc('.');
	let ms = dt % 1000;
	if (ms < 100) {
		rt::putc('0');
	};
	if (ms < 10) {
		rt::putc('0');
	};
	rt::printnum(ms);
	rt::print("s status ");
	rt::printnum(st);
	rt::println("");
	rt::exit_with(st);
};

// Joins words[from..to] with single spaces into the command buffer.
fn join(words: [lib::MAXWORDS][]u8, from: size, to: size) size = {
	let clen = 0z;
	for (let i = from; i < to; i += 1) {
		if (i > from && clen + 1 < len(cmdbuf)) {
			cmdbuf[clen] = (' ': u8);
			clen += 1;
		};
		for (let j = 0z; j < len(words[i]) && clen < len(cmdbuf); j += 1) {
			cmdbuf[clen] = words[i][j];
			clen += 1;
		};
	};
	return clen;
};
