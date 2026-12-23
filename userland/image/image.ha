use rt;

def WORK: size = 12 << 20;

@symbol("image_load") fn c_load(src: *[*]u8, n: size, mem: uintptr, memsz: size,
	out: uintptr, room: size, max: size, w: *size, h: *size) int;

let work: uintptr = 0;

export fn load(src: []u8, out: uintptr, room: size, max: size, w: *size,
		h: *size) bool = {
	if (len(src) == 0) {
		return false;
	};
	if (work == 0) {
		work = rt::page_alloc((WORK / 4096): u64);
		if (work == 0) {
			return false;
		};
	};
	return c_load(&src[0]: *[*]u8, len(src), work, WORK, out, room, max,
		w, h) != 0;
};
