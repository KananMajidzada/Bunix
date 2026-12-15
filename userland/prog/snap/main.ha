use lib;
use rt;

// Takes a snapshot of the framebuffer and writes it as a PPM picture. The
// screen size comes from /proc/fb ("width height") and the pixels are read
// back from /dev/fb, BGRA as they lie there; the file wants RGB in a P6
// raster. Without an argument the picture goes to /tmp/snap.ppm.
type raw = struct {
	data: uintptr,
	length: size,
	capacity: size,
};

let rawbuf = raw { data = 0, length = 0, capacity = 0 };
let rawout = raw { data = 0, length = 0, capacity = 0 };

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let outpath: []u8 = *(&"/tmp/snap.ppm": *[]u8);
	if (n >= 1) {
		outpath = words[0];
	};
	let buf: [32]u8 = [0...];
	const dn = rt::readfile("/proc/fb", buf[..]);
	let at = 0z;
	let w: u64 = 0;
	let h: u64 = 0;
	for (at < dn && (buf[at] == (' ': u8) || buf[at] == ('\n': u8))) {
		at += 1;
	};
	at += lib::number(buf[at..dn], &w);
	for (at < dn && (buf[at] == (' ': u8) || buf[at] == ('\n': u8))) {
		at += 1;
	};
	at += lib::number(buf[at..dn], &h);
	if (w == 0 || h == 0) {
		rt::println("snap: no framebuffer");
		rt::exit_with(1);
	};
	const npix = (w: size) * (h: size);
	const mem = rt::malloc(npix * 4);
	const base = match (mem) {
	case null =>
		rt::println("snap: out of memory");
		rt::exit_with(1);
	case let q: *opaque =>
		yield q: uintptr;
	};
	const pix = bytes_of(base, npix * 4);
	const got = rt::readfile("/dev/fb", pix);
	if (got < npix * 4) {
		rt::println("snap: cannot read framebuffer");
		rt::exit_with(1);
	};
	const hdr = make_header(w, h);
	const total = len(hdr) + npix * 3;
	const omem = rt::malloc(total);
	const obase = match (omem) {
	case null =>
		rt::println("snap: out of memory");
		rt::exit_with(1);
	case let q: *opaque =>
		yield q: uintptr;
	};
	const out = bytes_out(obase, total);
	for (let i = 0z; i < len(hdr); i += 1) {
		out[i] = hdr[i];
	};
	for (let i = 0z; i < npix; i += 1) {
		// The framebuffer holds BGRA; a PPM holds RGB.
		const s = i * 4;
		const d = len(hdr) + i * 3;
		out[d] = pix[s + 2];
		out[d + 1] = pix[s + 1];
		out[d + 2] = pix[s];
	};
	const written = rt::writefile(*(&outpath: *str), out);
	if (written != total) {
		rt::print("snap: cannot write ");
		rt::println(*(&outpath: *str));
		rt::exit_with(1);
	};
	rt::print("wrote ");
	rt::write(outpath);
	rt::print(" (");
	rt::printnum(w);
	rt::putc('x');
	rt::printnum(h);
	rt::println(")");
};

// A slice over memory this program owns, for buffers handed to the kernel.
fn bytes_of(p: uintptr, n: size) []u8 = {
	rawbuf.data = p;
	rawbuf.length = n;
	rawbuf.capacity = n;
	return *(&rawbuf: *[]u8);
};

// The output needs a header of its own from the pixels, since a slice
// points at the header that describes it.
fn bytes_out(p: uintptr, n: size) []u8 = {
	rawout.data = p;
	rawout.length = n;
	rawout.capacity = n;
	return *(&rawout: *[]u8);
};

let hdrbuf: [64]u8 = [0...];

// The P6 header: magic, size, and the maximum sample value.
fn make_header(w: u64, h: u64) []u8 = {
	let k = 0z;
	hdrbuf[k] = ('P': u8);
	k += 1;
	hdrbuf[k] = ('6': u8);
	k += 1;
	hdrbuf[k] = ('\n': u8);
	k += 1;
	k = put_num(hdrbuf[..], k, w);
	hdrbuf[k] = (' ': u8);
	k += 1;
	k = put_num(hdrbuf[..], k, h);
	hdrbuf[k] = ('\n': u8);
	k += 1;
	hdrbuf[k] = ('2': u8);
	k += 1;
	hdrbuf[k] = ('5': u8);
	k += 1;
	hdrbuf[k] = ('5': u8);
	k += 1;
	hdrbuf[k] = ('\n': u8);
	k += 1;
	return hdrbuf[..k];
};

fn put_num(buf: []u8, at: size, v: u64) size = {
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
	let out = at;
	for (let i = k; i < len(tmp); i += 1) {
		if (out < len(buf)) {
			buf[out] = tmp[i];
			out += 1;
		};
	};
	return out;
};
