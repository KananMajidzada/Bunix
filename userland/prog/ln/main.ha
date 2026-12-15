use lib;
use rt;

// Makes a symbolic link. There are no hard links on this system, so -s is
// the only form; anything else is told so plainly.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 1 || !lib::str_eq(words[0], *(&"-s": *[]u8))) {
		rt::println("ln: hard links not supported; use ln -s");
		rt::exit_with(1);
	};
	if (n != 3) {
		rt::println("usage: ln -s <target> <linkpath>");
		rt::exit_with(1);
	};
	if (!rt::symlink(*(&words[1]: *str), *(&words[2]: *str))) {
		rt::print("ln: cannot create link ");
		rt::println(*(&words[2]: *str));
		rt::exit_with(1);
	};
};
