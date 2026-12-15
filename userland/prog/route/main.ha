use lib;
use rt;

// Shows routes. This stack has the one default route.
export @symbol("main") fn main() void = {
	let buf: [2048]u8 = [0...];
	const n = rt::netinfo(buf[..]);
	let printed = false;
	let start = 0z;
	for (let i = 0z; i <= n; i += 1) {
		if (i == n || buf[i] == ('\n': u8)) {
			const line = buf[start..i];
			if (lib::has_prefix(line, *(&"route ": *[]u8))
					|| lib::has_prefix(line, *(&"addr ": *[]u8))) {
				rt::write(line);
				rt::println("");
				printed = true;
			};
			start = i + 1;
		};
	};
	if (!printed) {
		rt::println("no route info");
	};
};
