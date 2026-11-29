use lib;
use rt;

// A small system monitor. The kernel reports a process number and the command
// it was started with; the monitor adds uptime, live threads and free frames,
// then refreshes them while it runs. It is deliberately honest about what it
// knows: Bunix does not keep per-process CPU or memory counters yet.

def REFRESH_MS: u64 = 1000;

let scratch: [512]u8 = [0...];

fn eqstr(b: []u8, s: str) bool = return lib::str_eq(b, *(&s: *[]u8));

fn esc(s: str) void = {
	rt::write(*(&s: *[]u8));
};

fn clear() void = {
	esc("\x1b[2J\x1b[H");
};

fn readline(path: str) []u8 = {
	const n = rt::readfile(path, scratch[..]);
	return scratch[..n];
};

fn first_number(b: []u8) u64 = {
	let v = 0u64;
	let i = 0z;
	for (i < len(b) && (b[i] == (' ': u8) || b[i] == ('\t': u8))) {
		i += 1;
	};
	for (i < len(b) && b[i] >= ('0': u8) && b[i] <= ('9': u8)) {
		v = v * 10 + ((b[i] - ('0': u8)): u64);
		i += 1;
	};
	return v;
};

fn proc_count() u64 = {
	const list = rt::ps();
	let n = 0u64;
	for (let i = 0z; i < len(list); i += 1) {
		if (list[i] == ('\n': u8)) {
			n += 1;
		};
	};
	return n;
};

fn self_pid() u64 = return first_number(readline("/proc/self"));

fn header() void = {
	rt::print("Bunix top  up ");
	rt::printnum(rt::millis() / 1000);
	rt::print("s  tasks ");
	rt::printnum(proc_count());
	rt::print("  ");
	const mem = readline("/proc/mem");
	if (len(mem) > 1) {
		rt::write(mem[..len(mem) - 1]);
	} else {
		rt::print("memory unknown");
	};
	rt::println("");
};

fn draw(msg: str) void = {
	clear();
	header();
	rt::println("  PID COMMAND");
	const list = rt::ps();
	const rows = rt::screen_rows();
	let limit = if (rows > 5) (rows - 5): size else 1z;
	let shown = 0z;
	let start = 0z;
	for (let i = 0z; i <= len(list) && shown < limit; i += 1) {
		if (i == len(list) || list[i] == ('\n': u8)) {
			if (i > start) {
				rt::write(list[start..i]);
				rt::println("");
				shown += 1;
			};
			start = i + 1;
		};
	};
	if (len(msg) > 0) {
		rt::print(msg);
		rt::println("");
	};
	rt::println("q quit  r refresh  k kill pid");
};

fn kill_prompt() void = {
	rt::print("kill pid: ");
	let digits: [20]u8 = [0...];
	let n = 0z;
	for (true) {
		const c = rt::getchar();
		if (c == ('\r': u8) || c == ('\n': u8)) {
			break;
		};
		if (c == 0x03 || c == 0x1B) {
			draw("kill cancelled");
			return;
		};
		if (c == 0x7F || c == 0x08) {
			if (n > 0) {
				n -= 1;
				rt::putc(0x08);
				rt::putc((' ': u8));
				rt::putc(0x08);
			};
			continue;
		};
		if (c < ('0': u8) || c > ('9': u8) || n >= len(digits)) {
			continue;
		};
		digits[n] = c;
		n += 1;
		rt::putc(c);
	};
	const id = first_number(digits[..n]);
	if (id == 0) {
		draw("kill: no pid given");
		return;
	};
	if (id == self_pid()) {
		draw("kill: refusing to stop top");
		return;
	};
	if (rt::kill(id)) {
		draw("killed process");
	} else {
		draw("kill: no such process");
	};
};

fn snapshot() void = {
	header();
	rt::println("  PID COMMAND");
	const list = rt::ps();
	rt::write(list);
	if (len(list) > 0 && list[len(list) - 1] != ('\n': u8)) {
		rt::println("");
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n > 0 && eqstr(words[0], "-n") && n > 1 &&
			eqstr(words[1], "1")) {
		snapshot();
		return;
	};
	if (n > 0 && eqstr(words[0], "-1")) {
		snapshot();
		return;
	};
	if (n > 0 && !eqstr(words[0], "")) {
		rt::println("usage: top [-n 1]");
		return;
	};

	let msg = "";
	let next = rt::millis();
	for (true) {
		const now = rt::millis();
		if (now >= next) {
			next = now + REFRESH_MS;
			draw(msg);
			msg = "";
		};
		const c = rt::readchr();
		if (c == ('q': u8) || c == ('Q': u8) || c == 0x03) {
			return;
		};
		if (c == ('r': u8) || c == ('R': u8)) {
			next = 0;
		} else if (c == ('k': u8) || c == ('K': u8)) {
			kill_prompt();
			next = 0;
		};
		rt::cop();
	};
};
