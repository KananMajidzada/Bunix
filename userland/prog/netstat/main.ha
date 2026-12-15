use lib;
use rt;

// Shows sockets and the local address.
export @symbol("main") fn main() void = {
	let buf: [2048]u8 = [0...];
	const n = rt::netinfo(buf[..]);
	let start = 0z;
	for (let i = 0z; i <= n; i += 1) {
		if (i == n || buf[i] == ('\n': u8)) {
			const line = buf[start..i];
			if (lib::has_prefix(line, *(&"addr ": *[]u8))
					|| lib::has_prefix(line, *(&"sock ": *[]u8))) {
				rt::write(line);
				rt::println("");
			};
			start = i + 1;
		};
	};
};
