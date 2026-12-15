use rt;

// Makes an empty file in /tmp and prints its name.
export @symbol("main") fn main() void = {
	let seed = rt::millis();
	for (let tries = 0z; tries < 1000; tries += 1) {
		seed = seed * 6364136223846793005u64 + 1442695040888963407u64;
		let path: [48]u8 = [0...];
		const pre = *(&"/tmp/tmp.": *[]u8);
		let n = 0z;
		for (let i = 0z; i < len(pre); i += 1) {
			path[n] = pre[i];
			n += 1;
		};
		let num = (seed >> 20) % 100000000u64;
		let rev: [16]u8 = [0...];
		let rn = 0z;
		if (num == 0) {
			rev[rn] = ('0': u8);
			rn += 1;
		};
		for (num > 0) {
			rev[rn] = ('0': u8) + ((num % 10): u8);
			rn += 1;
			num /= 10;
		};
		for (rn > 0) {
			rn -= 1;
			path[n] = rev[rn];
			n += 1;
		};
		const ps = *(&path[..n]: *str);
		if (!rt::exists(ps)) {
			const empty: [1]u8 = [0];
			_ = rt::writefile(ps, empty[..0]);
			rt::println(ps);
			return;
		};
	};
	rt::println("mktemp: no free name");
	rt::exit_with(1);
};
