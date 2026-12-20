use lib;
use rt;

// Plays a WAV file. The RIFF header is walked chunk by chunk to find the
// fmt and data pieces. Eight-bit samples are unsigned, so they are turned
// into signed sixteen-bit ones (and a mono eight-bit file becomes stereo);
// sixteen-bit samples go through as they are. The data is read and played
// in chunks, so a song is not limited by the size of a single buffer: the
// audio device waits for the card between writes and handles the pacing.
// Only one chunk of input and its largest possible conversion are held at
// once, which keeps memory use small.
let hdr: [4096]u8 = [0...];
let inbuf: [8192]u8 = [0...];
let outbuf: [32768]u8 = [0...];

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
	if (bits != 8 && bits != 16) {
		rt::println("play: unsupported sample size");
		rt::exit_with(1);
	};
	let outch = channels;
	if (bits == 8 && channels == 1) {
		outch = 2;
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

	// Stream the data chunk one piece at a time. The card's FIFO fills
	// and drains as we go, so the file can be far larger than inbuf.
	let played = 0z;
	for (played < dsize: size) {
		let step = len(inbuf);
		if (step > dsize: size - played) {
			step = dsize: size - played;
		};
		const got = rt::readat(*(&path: *str), (doff + played): u64,
			inbuf[..step]);
		if (got == 0) {
			break;
		};
		let outlen = 0z;
		if (bits == 16) {
			for (let i = 0z; i < got; i += 1) {
				outbuf[outlen] = inbuf[i];
				outlen += 1;
			};
		} else {
			// Unsigned 8-bit to signed 16-bit: centre on 128 and
			// shift up into the high byte. Mono is doubled up.
			for (let i = 0z; i < got; i += 1) {
				const s = ((inbuf[i]: i32) - 128) << 8;
				outbuf[outlen] = (s & 0xFF): u8;
				outlen += 1;
				outbuf[outlen] = ((s >> 8) & 0xFF): u8;
				outlen += 1;
				if (outch == 2 && channels == 1) {
					outbuf[outlen] = (s & 0xFF): u8;
					outlen += 1;
					outbuf[outlen] = ((s >> 8) & 0xFF): u8;
					outlen += 1;
				};
			};
		};
		const wrote = rt::writefile("/dev/audio", outbuf[..outlen]);
		if (wrote != outlen) {
			rt::println("play: audio write failed");
			rt::exit_with(1);
		};
		played += got;
	};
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
