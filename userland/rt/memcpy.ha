export fn memcpy(dest: *opaque, src: *const opaque, n: size) void = {
	let d = dest: uintptr;
	let s = src: uintptr;
	if (n == 0) {
		return;
	};
	if ((d < s && d + n > s) || (s < d && s + n > d)) {
		for (let i = 0z; i < n; i += 1) {
			*((d + i): *u8) = *((s + i): *u8);
		};
		return;
	};
	let i = 0z;
	for (i + 8 <= n; i += 8) {
		*((d + i): *u64) = *((s + i): *u64);
	};
	for (i < n) {
		*((d + i): *u8) = *((s + i): *u8);
		i += 1;
	};
};
