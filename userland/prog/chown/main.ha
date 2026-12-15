use lib;
use rt;

// Gives files to a user. Uids on this system run from 0 to 15 and are
// stored in the top bits of the file's mode word.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 2) {
		rt::println("usage: chown <uid> <path>...");
		rt::exit_with(1);
	};
	let uid: u64 = 0;
	if (lib::number(words[0], &uid) != len(words[0]) || uid > 15) {
		rt::print("chown: not a user id (0-15): ");
		rt::println(*(&words[0]: *str));
		rt::exit_with(1);
	};
	let failed = false;
	for (let i = 1z; i < n; i += 1) {
		if (!rt::chown(*(&words[i]: *str), uid)) {
			rt::print("chown: cannot chown ");
			rt::println(*(&words[i]: *str));
			failed = true;
		};
	};
	if (failed) {
		rt::exit_with(1);
	};
};
