use rt;

// Prints the argument, or y, over and over.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let line: [512]u8 = [0...];
	let n = 0z;
	if (len(arg) == 0) {
		line[n] = ('y': u8);
		n += 1;
	} else {
		for (n < len(arg) && n < len(line)) {
			line[n] = arg[n];
			n += 1;
		};
	};
	if (n < len(line)) {
		line[n] = ('\n': u8);
		n += 1;
	};
	for (true) {
		rt::write(line[..n]);
	};
};
