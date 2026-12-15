use lib;
use rt;

// Says its words back. -n leaves the newline off.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	let arg = *(&a: *[]u8);
	let nl = true;
	if (len(arg) >= 2 && arg[0] == ('-': u8) && arg[1] == ('n': u8)
			&& (len(arg) == 2 || arg[2] == (' ': u8) || arg[2] == ('\t': u8))) {
		nl = false;
		arg = arg[2..];
		for (len(arg) > 0 && (arg[0] == (' ': u8) || arg[0] == ('\t': u8))) {
			arg = arg[1..];
		};
	};
	let end = len(arg);
	for (end > 0 && (arg[end - 1] == (' ': u8) || arg[end - 1] == ('\t': u8))) {
		end -= 1;
	};
	rt::write(arg[..end]);
	if (nl) {
		rt::println("");
	};
};
