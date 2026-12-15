use lib;
use posix;
use rt;

// Runs a command with words from the input as extra words: xargs [-n n] cmd.
// The input is the keyboard, or a trailing file word (a pipe), as usual.

fn slurp(path: []u8, have: bool, buf: []u8) size = {
	if (have) {
		return rt::readfile(*(&path: *str), buf);
	};
	let n = 0z;
	for (n < len(buf)) {
		const k = posix::read(posix::STDIN, buf[n..]);
		if (k == 0) {
			break;
		};
		n += k;
	};
	return n;
};

fn run_words(cmd: []u8, extra: []u8) u64 = {
	let line: [1024]u8 = [0...];
	let n = 0z;
	for (let i = 0z; i < len(cmd) && n < len(line); i += 1) {
		line[n] = cmd[i];
		n += 1;
	};
	for (let i = 0z; i < len(extra) && n < len(line); i += 1) {
		line[n] = extra[i];
		n += 1;
	};
	const pid = rt::spawn_shared(*(&line[..n]: *str));
	if (pid == ~0u64) {
		return 127;
	};
	for (rt::alive(pid)) {
		rt::cop();
	};
	return rt::status(pid);
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let per: u64 = 0;
	let cmd: [512]u8 = [0...];
	let cn = 0z;
	let inpath: []u8 = words[0][0..0];
	let have_in = false;
	let i = 0z;
	for (i < n) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-n": *[]u8)) && cn == 0) {
			if (i + 1 >= n) {
				rt::println("usage: xargs [-n count] <command>");
				rt::exit_with(1);
			};
			i += 1;
			if (lib::number(words[i], &per) == 0 || per == 0) {
				rt::println("xargs: bad count");
				rt::exit_with(1);
			};
		} else {
			if (cn > 0 && cn < len(cmd)) {
				cmd[cn] = (' ': u8);
				cn += 1;
			};
			for (let j = 0z; j < len(w) && cn < len(cmd); j += 1) {
				cmd[cn] = w[j];
				cn += 1;
			};
		};
		i += 1;
	};
	// A trailing word naming a file is the input, not part of the command.
	if (cn > 0) {
		let at = 0z;
		let last = 0z;
		let laststart = 0z;
		for (let j = 0z; j < cn; j += 1) {
			if (cmd[j] == (' ': u8)) {
				laststart = j + 1;
				at = j;
			};
		};
		last = at;
		_ = laststart;
		const cand = cmd[laststart..cn];
		if (rt::exists(*(&cand: *str)) && !rt::isdir(*(&cand: *str))) {
			inpath = cand[0..len(cand)];
			have_in = true;
			cn = last;
		};
	};
	if (cn == 0) {
		const d = *(&"echo": *[]u8);
		for (let j = 0z; j < len(d); j += 1) {
			cmd[cn] = d[j];
			cn += 1;
		};
	};
	const window = rt::page_alloc(16);
	const buf = (window: *[65536]u8)[..];
	const flen = slurp(inpath, have_in, buf);
	let extra: [1024]u8 = [0...];
	let en = 0z;
	let used = 0u64;
	let status: u64 = 0;
	let tok: [256]u8 = [0...];
	let tn = 0z;
	let flush = false;
	for (let i = 0z; i <= flen; i += 1) {
		const c = if (i < flen) buf[i] else (' ': u8);
		if (c == (' ': u8) || c == ('\t': u8) || c == ('\n': u8) || c == ('\r': u8)) {
			if (tn > 0) {
				if (en > 0 && en < len(extra)) {
					extra[en] = (' ': u8);
					en += 1;
				};
				for (let j = 0z; j < tn && en < len(extra); j += 1) {
					extra[en] = tok[j];
					en += 1;
				};
				tn = 0;
				used += 1;
				if (per > 0 && used >= per) {
					flush = true;
				};
			};
		} else if (tn < len(tok)) {
			tok[tn] = c;
			tn += 1;
		};
		if (flush) {
			status = run_words(cmd[..cn], extra[..en]);
			en = 0;
			used = 0;
			flush = false;
		};
	};
	if (en > 0 || used > 0) {
		status = run_words(cmd[..cn], extra[..en]);
	};
	if (status != 0) {
		rt::exit_with(status);
	};
};

