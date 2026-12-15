use lib;
use rt;

// Sets the permission bits of files from an octal mode, as in "chmod 755
// prog". The mode is the low twelve bits of the file's mode word.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 2) {
		rt::println("usage: chmod <octal> <path>...");
		rt::exit_with(1);
	};
	let mode: u64 = 0;
	let bad = len(words[0]) == 0;
	for (let i = 0z; i < len(words[0]); i += 1) {
		const c = words[0][i];
		if (c < ('0': u8) || c > ('7': u8)) {
			bad = true;
			break;
		};
		mode = mode * 8 + ((c - ('0': u8)): u64);
	};
	if (bad) {
		rt::print("chmod: not an octal mode: ");
		rt::println(*(&words[0]: *str));
		rt::exit_with(1);
	};
	let failed = false;
	for (let i = 1z; i < n; i += 1) {
		if (!rt::chmod(*(&words[i]: *str), mode)) {
			rt::print("chmod: cannot chmod ");
			rt::println(*(&words[i]: *str));
			failed = true;
		};
	};
	if (failed) {
		rt::exit_with(1);
	};
};
