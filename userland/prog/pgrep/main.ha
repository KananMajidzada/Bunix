use lib;
use rt;

// Prints the number of every process whose command contains the pattern.
// With -x the whole command must equal the pattern instead. No match is
// not an error to look at, but it is reported in the exit status.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let exact = false;
	let pat: []u8 = line[0..0];
	let have = false;
	for (let i = 0z; i < n; i += 1) {
		if (!have && lib::str_eq(words[i], *(&"-x": *[]u8))) {
			exact = true;
		} else if (!have) {
			pat = words[i];
			have = true;
		};
	};
	if (!have) {
		rt::println("usage: pgrep [-x] <pattern>");
		rt::exit_with(1);
	};
	const list = rt::ps();
	let found = false;
	let start = 0z;
	for (let i = 0z; i <= len(list); i += 1) {
		if (i == len(list) || list[i] == ('\n': u8)) {
			if (i > start) {
				const ln = list[start..i];
				let pid: u64 = 0;
				const used = lib::number(ln, &pid);
				if (used > 0 && used < len(ln)) {
					// The command follows the number and its space.
					let cs = used;
					for (cs < len(ln) && ln[cs] == (' ': u8)) {
						cs += 1;
					};
					const cmd = ln[cs..];
					let hit = lib::contains(cmd, pat);
					if (exact) {
						hit = lib::str_eq(cmd, pat);
					};
					if (hit) {
						rt::printnum(pid);
						rt::println("");
						found = true;
					};
				};
			};
			start = i + 1;
		};
	};
	if (!found) {
		rt::exit_with(1);
	};
};
