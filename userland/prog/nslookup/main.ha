use lib;
use rt;

// Resolves a name and prints the address.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n < 1) {
		rt::println("usage: nslookup <name>");
		rt::exit_with(1);
	};
	const r = lib::resolve(words[0]);
	if (!r.1) {
		rt::print("nslookup: cannot resolve ");
		rt::println(*(&words[0]: *str));
		rt::exit_with(1);
	};
	rt::write(words[0]);
	rt::print(" -> ");
	lib::print_ip(r.0);
	rt::println("");
};
