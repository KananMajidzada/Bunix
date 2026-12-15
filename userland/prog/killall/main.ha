use lib;
use rt;

// Sends a signal to every process whose command name matches. The signal
// defaults to TERM and can be given as -9, -KILL or -s NAME. A process
// matches when the first word of its command, stripped of any path, is the
// pattern or contains it.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let sig: u64 = 15;
	let pats: [lib::MAXWORDS][]u8 = [[]...];
	let npat = 0z;
	let i = 0z;
	for (i < n) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-s": *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: killall [-SIGNAL | -s NAME] <pattern>...");
				rt::exit_with(1);
			};
			sig = sig_of(words[i + 1]);
			i += 2;
		} else if (len(w) > 1 && w[0] == ('-': u8)) {
			sig = sig_of(w[1..]);
			i += 1;
		} else {
			break;
		};
	};
	for (i < n) {
		pats[npat] = words[i];
		npat += 1;
		i += 1;
	};
	if (npat == 0) {
		rt::println("usage: killall [-SIGNAL | -s NAME] <pattern>...");
		rt::exit_with(1);
	};
	let signaled = false;
	const list = rt::ps();
	let start = 0z;
	for (let k = 0z; k <= len(list); k += 1) {
		if (k == len(list) || list[k] == ('\n': u8)) {
			if (k > start) {
				const ln = list[start..k];
				let pid: u64 = 0;
				const used = lib::number(ln, &pid);
				if (used > 0 && used < len(ln)) {
					let cs = used;
					for (cs < len(ln) && ln[cs] == (' ': u8)) {
						cs += 1;
					};
					if (matches_any(ln[cs..], pats, npat)) {
						if (rt::sigsend(pid, sig)) {
							rt::printnum(pid);
							rt::println("");
							signaled = true;
						};
					};
				};
			};
			start = k + 1;
		};
	};
	if (!signaled) {
		rt::exit_with(1);
	};
};

// The name of a process is the first word of its command with any leading
// path taken off, so "/bin/sh" is matched by "sh".
fn matches_any(cmd: []u8, pats: [lib::MAXWORDS][]u8, npat: size) bool = {
	let end = len(cmd);
	for (let i = 0z; i < len(cmd); i += 1) {
		if (cmd[i] == (' ': u8)) {
			end = i;
			break;
		};
	};
	let base = cmd[..end];
	for (let i = 0z; i < end; i += 1) {
		if (cmd[i] == ('/': u8)) {
			base = cmd[i + 1..end];
		};
	};
	for (let i = 0z; i < npat; i += 1) {
		if (lib::str_eq(base, pats[i]) || lib::contains(base, pats[i])) {
			return true;
		};
	};
	return false;
};

// A signal written as a number, or by the names HUP, INT, QUIT, KILL,
// TERM, USR1 and USR2 (a SIG prefix is allowed too).
fn sig_of(w: []u8) u64 = {
	let name = w;
	if (lib::has_prefix(name, *(&"SIG": *[]u8)) && len(name) > 3) {
		name = name[3..];
	};
	if (lib::str_eq(name, *(&"HUP": *[]u8))) {
		return 1;
	};
	if (lib::str_eq(name, *(&"INT": *[]u8))) {
		return 2;
	};
	if (lib::str_eq(name, *(&"QUIT": *[]u8))) {
		return 3;
	};
	if (lib::str_eq(name, *(&"KILL": *[]u8))) {
		return 9;
	};
	if (lib::str_eq(name, *(&"TERM": *[]u8))) {
		return 15;
	};
	if (lib::str_eq(name, *(&"USR1": *[]u8))) {
		return 10;
	};
	if (lib::str_eq(name, *(&"USR2": *[]u8))) {
		return 12;
	};
	let v: u64 = 0;
	if (lib::number(name, &v) > 0) {
		return v;
	};
	rt::print("killall: unknown signal: ");
	rt::println(*(&w: *str));
	rt::exit_with(1);
};
