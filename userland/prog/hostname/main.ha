use rt;

// Prints this machine's name: the hostname= setting in /dev/cfg, else bunix.
export @symbol("main") fn main() void = {
	let buf: [256]u8 = [0...];
	for (let i = 0z; i < len(buf); i += 1) {
		buf[i] = 0;
	};
	const n = rt::readfile("/dev/cfg", buf[..]);
	let at = 0z;
	for (at < n) {
		let end = at;
		for (end < n && buf[end] != ('\n': u8)) {
			end += 1;
		};
		const key = "hostname=";
		const kb = *(&key: *[]u8);
		if (end - at > len(kb)) {
			let same = true;
			for (let i = 0z; i < len(kb); i += 1) {
				if (buf[at + i] != kb[i]) {
					same = false;
				};
			};
			if (same) {
				rt::write(buf[at + len(kb)..end]);
				rt::println("");
				return;
			};
		};
		at = end + 1;
	};
	rt::println("bunix");
};
