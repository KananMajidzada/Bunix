use lib;
use rt;

// Plays a WAV file. The RIFF header is walked chunk by chunk to find the
// fmt and data pieces. Eight-bit samples are unsigned, so they are turned
// into signed sixteen-bit ones (and a mono eight-bit file becomes stereo);
// sixteen-bit samples go through as they are. The converted sound is built
// in memory and handed to /dev/audio in one write: going through the Posix
// layer would cap the buffer at 64K and only flush it when the file was
// closed, which is neither better nor more streaming. A file whose
// converted sound would pass the buffer is refused.
let hdr: [4096]u8 = [0...];
let chunk: [4096]u8 = [0...];
let outbuf: [262144]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n < 1) {
		rt::println("usage: play <file.wav>");
		rt::exit_with(1);
	};
	const path = words[0];
	if (!rt::exists(*(&path: *str))) {
		rt::print("play: cannot open ");
		rt::println(*(&path: *str));
		rt::exit_with(1);
	};
	const hn = rt::readfile(*(&path: *str), hdr[..]);
	if (hn < 44 || !id_eq(hdr, 0, "RIFF") || !id_eq(hdr, 8, "WAVE")) {
		rt::println("play: not a WAV file");
		rt::exit_with(1);
	};
	let rate: u64 = 0;
	let channels: u64 = 0;
	let bits: u64 = 0;
	let doff = 0z;
	let dsize: u64 = 0;
	let have_fmt = false;
	let have_data = false;
	let pos = 12z;
	for (pos + 8 <= hn) {
		const csize = u32le(hdr, pos + 4);
		const body = pos + 8;
		if (id_eq(hdr, pos, "fmt ") && csize >= 16) {
			channels = u16le(hdr, body + 2): u64;
			rate = u32le(hdr, body + 4): u64;
			bits = u16le(hdr, body + 14): u64;
			have_fmt = true;
		} else if (id_eq(hdr, pos, "data")) {
			doff = body;
			dsize = csize;
			have_data = true;
		};
		// Chunks are padded to even sizes.
		pos = body + csize: size + (csize % 2): size;
	};
	if (!have_fmt || !have_data || channels < 1 || channels > 2) {
		rt::println("play: not a WAV file");
		rt::exit_with(1);
	};
	let outch = channels;
	let outlen = 0z;
	if (bits == 16) {
		if (dsize > len(outbuf): u64) {
			too_large();
		};
		outlen = dsize: size;
		let finished = 0z;
		for (finished < dsize: size) {
			let step = len(chunk);
			if (step > dsize: size - finished) {
				step = dsize: size - finished;
			};
			const k = rt::readat(*(&path: *str), (doff + finished): u64,
				chunk[..step]);
			if (k == 0) {
				outlen = finished;
				break;
			};
			for (let i = 0z; i < k; i += 1) {
				outbuf[finished + i] = chunk[i];
			};
			finished += k;
		};
	} else if (bits == 8) {
		// One unsigned byte becomes one signed 16-bit sample, doubled
		// up when the file is mono.
		let per = 2u64;
		if (channels == 1) {
			outch = 2;
			per = 4;
		};
		if (dsize * per > len(outbuf): u64) {
			too_large();
		};
		let finished = 0z;
		for (finished < dsize: size) {
			let step = len(chunk);
			if (step > dsize: size - finished) {
				step = dsize: size - finished;
			};
			const k = rt::readat(*(&path: *str), (doff + finished): u64,
				chunk[..step]);
			if (k == 0) {
				break;
			};
			for (let i = 0z; i < k; i += 1) {
				// Unsigned 8-bit to signed 16-bit: centre on 128
				// and shift up into the high byte.
				const s = ((chunk[i]: i32) - 128) << 8;
				outbuf[outlen] = (s & 0xFF): u8;
				outlen += 1;
				outbuf[outlen] = ((s >> 8) & 0xFF): u8;
				outlen += 1;
				if (channels == 1) {
					outbuf[outlen] = (s & 0xFF): u8;
					outlen += 1;
					outbuf[outlen] = ((s >> 8) & 0xFF): u8;
					outlen += 1;
				};
			};
			finished += k;
		};
	} else {
		rt::println("play: unsupported sample size");
		rt::exit_with(1);
	};
	// /dev/audioctl takes "rate channels bits".
	let ctl: [48]u8 = [0...];
	let k = 0z;
	put_num(ctl[..], &k, rate);
	ctl[k] = (' ': u8);
	k += 1;
	put_num(ctl[..], &k, outch);
	ctl[k] = (' ': u8);
	k += 1;
	put_num(ctl[..], &k, 16);
	ctl[k] = ('\n': u8);
	k += 1;
	_ = rt::writefile("/dev/audioctl", ctl[..k]);
	_ = rt::writefile("/dev/audio", outbuf[..outlen]);
};

fn too_large() never = {
	rt::println("play: file too large");
	rt::exit_with(1);
};

fn id_eq(b: []u8, at: size, id: str) bool = {
	const want = *(&id: *[]u8);
	if (at + len(want) > len(b)) {
		return false;
	};
	for (let i = 0z; i < len(want); i += 1) {
		if (b[at + i] != want[i]) {
			return false;
		};
	};
	return true;
};

fn u16le(b: []u8, at: size) u32 = {
	if (at + 1 >= len(b)) {
		return 0;
	};
	return (b[at]: u32) | (((b[at + 1]: u32)) << 8);
};

fn u32le(b: []u8, at: size) u64 = {
	if (at + 3 >= len(b)) {
		return 0;
	};
	let v: u64 = 0;
	for (let i = 0z; i < 4; i += 1) {
		v |= (b[at + i]: u64) << ((i * 8): u64);
	};
	return v;
};

fn put_num(buf: []u8, at: *size, v: u64) void = {
	let tmp: [20]u8 = [0...];
	let k = len(tmp);
	if (v == 0) {
		k -= 1;
		tmp[k] = ('0': u8);
	} else {
		let x = v;
		for (x > 0) {
			k -= 1;
			tmp[k] = ('0': u8) + (x % 10): u8;
			x /= 10;
		};
	};
	for (let i = k; i < len(tmp); i += 1) {
		if (*at < len(buf)) {
			buf[*at] = tmp[i];
			*at += 1;
		};
	};
};
