use lib;
use rt;

// The machine this is running on.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let all = false;
	let sys = false;
	let rel = false;
	let mach = false;
	let node = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-a": *[]u8))) {
			all = true;
		} else if (lib::str_eq(w, *(&"-s": *[]u8))) {
			sys = true;
		} else if (lib::str_eq(w, *(&"-r": *[]u8))) {
			rel = true;
		} else if (lib::str_eq(w, *(&"-m": *[]u8))) {
			mach = true;
		} else if (lib::str_eq(w, *(&"-n": *[]u8))) {
			node = true;
		} else {
			rt::println("usage: uname [-a|-s|-r|-m|-n]");
			return;
		};
	};
	if (!all && !sys && !rel && !mach && !node) {
		sys = true;
	};
	if (all) {
		rt::println("Bunix bunix 0.1 x86_64");
		return;
	};
	let first = true;
	if (sys) {
		rt::print("Bunix");
		first = false;
	};
	if (node) {
		if (!first) { rt::print(" "); };
		rt::print("bunix");
		first = false;
	};
	if (rel) {
		if (!first) { rt::print(" "); };
		rt::print("0.1");
		first = false;
	};
	if (mach) {
		if (!first) { rt::print(" "); };
		rt::print("x86_64");
		first = false;
	};
	rt::println("");
};
