use boot;

@symbol("_kernel_end") const kernel_end: [*]u8;

def PAGE: uintptr = 4096;

let base: uintptr = 0;
let nframes: u64 = 0;
let lowest: u64 = 0;

fn byte(i: u64) *u8 = {
	return (base + (i >> 3): uintptr): *u8;
};

fn test(i: u64) bool = {
	const b = byte(i);
	return (*b & (1: u8 << ((i & 7): u8))) != 0;
};

fn set(i: u64) void = {
	const b = byte(i);
	*b |= 1: u8 << ((i & 7): u8);
};

fn clear(i: u64) void = {
	const b = byte(i);
	*b &= ~(1: u8 << ((i & 7): u8));
	if (i < lowest) {
		lowest = i;
	};
};

export fn init(mb: *boot::info) void = {
	const top = 0x100000 + (mb.mem_upper: u64) * 1024;
	nframes = top / (PAGE: u64);
	lowest = nframes;
	const bytes = (nframes + 7) / 8;

	base = (&kernel_end: uintptr + PAGE - 1) & ~(PAGE - 1);

	let p = base;
	const bend = base + (bytes: uintptr);
	for (p < bend) {
		*(p: *u8) = 0xFF;
		p += 1;
	};

	const reserved = (((bend + PAGE - 1) & ~(PAGE - 1)) / PAGE): u64;
	if ((mb.flags & boot::FLAG_MMAP) != 0) {
		let q = mb.mmap_addr: uintptr;
		const mend = q + (mb.mmap_length: uintptr);
		for (q < mend) {
			const e = q: *boot::mmap_entry;
			if (e.typ == boot::TYPE_AVAILABLE && e.length > 0) {
				const lo = e.base / (PAGE: u64);
				if (lo >= nframes) {
					q += (e.sz + 4): uintptr;
					continue;
				};
				let end = ~0u64;
				if (e.length <= ~0u64 - e.base) {
					end = e.base + e.length;
				};
				let hi = end / (PAGE: u64);
				if (hi > nframes) {
					hi = nframes;
				};
				for (let i = lo; i < hi; i += 1) {
					clear(i);
				};
			};
			q += (e.sz + 4): uintptr;
		};
	} else {
		// No map means all memory above the kernel is usable; our boot sector
		// reports none.
		for (let i = reserved; i < nframes; i += 1) {
			clear(i);
		};
	};

	for (let i = 0u64; i < reserved; i += 1) {
		set(i);
	};
};

export fn frame_alloc() uintptr = {
	for (let i = 0u64; i < nframes; i += 1) {
		if (!test(i)) {
			set(i);
			return (i * (PAGE: u64)): uintptr;
		};
	};
	return 0;
};

export fn frames_alloc(count: u64) uintptr = {
	if (count == 0 || count > nframes) {
		return 0;
	};
	for (lowest < nframes && test(lowest)) {
		lowest += 1;
	};
	let run = 0u64;
	let start = 0u64;
	for (let i = lowest; i < nframes; i += 1) {
		if (test(i)) {
			run = 0;
			continue;
		};
		if (run == 0) {
			start = i;
		};
		run += 1;
		if (run == count) {
			for (let j = start; j < start + count; j += 1) {
				set(j);
			};
			return (start * (PAGE: u64)): uintptr;
		};
	};
	return 0;
};

export fn release(addr: uintptr) void = {
	if (addr == 0 || (addr & (PAGE - 1)) != 0) {
		return;
	};
	const idx = (addr / PAGE): u64;
	if (idx < nframes) {
		clear(idx);
	};
};

export fn release_run(addr: uintptr, count: u64) void = {
	if (addr == 0 || (addr & (PAGE - 1)) != 0 || count == 0) {
		return;
	};
	const start = (addr / PAGE): u64;
	if (start >= nframes) {
		return;
	};
	let end = nframes;
	if (count < nframes - start) {
		end = start + count;
	};
	for (let i = start; i < end; i += 1) {
		clear(i);
	};
};

// Hold a physical range out of the allocator.
export fn reserve(base: uintptr, count: u64) void = {
	const lo = (base / PAGE): u64;
	if (lo >= nframes) {
		return;
	};
	let end = ~0u64;
	if (count <= ~0u64 - (base: u64)) {
		end = (base: u64) + count;
	};
	let hi = end / (PAGE: u64);
	if (hi > nframes) {
		hi = nframes;
	};
	for (let i = lo; i < hi; i += 1) {
		set(i);
	};
};

export fn free_frames() u64 = {
	let n = 0u64;
	for (let i = 0u64; i < nframes; i += 1) {
		if (!test(i)) {
			n += 1;
		};
	};
	return n;
};

export fn total_frames() u64 = nframes;
