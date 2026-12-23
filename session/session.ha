// Sessions are opaque numbers; the compositor decides what a window is.

@symbol("sched.bind_shell") fn sched_bind(id: size, ses: size) void;
@symbol("sched.set_spawn_ses") fn sched_set_spawn(wi: size) void;

def MAXOUT: size = 65536;

let out: [MAXOUT]u8 = [0...];
let outhead: size = 0;
let outtail: size = 0;
let outcount: size = 0;
let watched = false;

export fn watch(on: bool) void = {
	watched = on;
	outhead = 0;
	outtail = 0;
	outcount = 0;
	exith = 0;
	exitt = 0;
	exitn = 0;
	sizes = [0...];
};

let sizes: [MAXSESSIONS * 2]u8 = [0...];

export fn size_write(data: []u8, off: u64) size = {
	_ = off;
	if (len(data) < 3 || data[0]: size >= MAXSESSIONS) {
		return 0;
	};
	sizes[data[0] * 2] = data[1];
	sizes[data[0] * 2 + 1] = data[2];
	return len(data);
};

export fn text_size(ses: size, rows: *size, cols: *size) bool = {
	if (ses >= MAXSESSIONS || sizes[ses * 2] == 0) {
		return false;
	};
	*rows = sizes[ses * 2]: size;
	*cols = sizes[ses * 2 + 1]: size;
	return true;
};

export fn room() size = (MAXOUT - outcount) / 2;

let focused: size = 0;
let targetses: size = ~0z;

// Falls back to focus until the scheduler sets it on a switch.
export fn target() size = {
	if (targetses != ~0z) {
		return targetses;
	};
	return focused;
};

export fn focus() size = return focused;
export fn set_focus(ses: size) void = focused = ses;
export fn set_target(ses: size) void = targetses = ses;

// Set before spawn: a shell's first output goes to its session.
export fn set_spawn(ses: size) void = sched_set_spawn(ses);

// Tags are opaque labels; waiters compare generations.
export def MAXSESSIONS: size = 6;
export def TAGLEN: size = 32;

type record = struct {
	used: bool,
	tag: [TAGLEN]u8,
	taglen: size,
	gen: u64,
};

let records: [MAXSESSIONS]record = [record {
	used = false, tag = [0...], taglen = 0, gen = 0,
}...];

// Session 0 is the boot shell's; naming a session is optional.
export fn note(ses: size) void = {
	if (ses < MAXSESSIONS) {
		records[ses].used = true;
	};
};

fn putn(buf: []u8, v: u64) size = {
	let tmp: [20]u8 = [0...];
	let i = 0z;
	let x = v;
	if (x == 0) {
		tmp[0] = '0': u8;
		i = 1;
	} else {
		for (x > 0) {
			tmp[i] = ((x % 10): u8) + ('0': u8);
			i += 1;
			x /= 10;
		};
	};
	let n = 0z;
	for (i > 0 && n < len(buf)) {
		i -= 1;
		buf[n] = tmp[i];
		n += 1;
	};
	return n;
};

fn puts(buf: []u8, s: str) size = {
	const b = *(&s: *[]u8);
	let n = 0z;
	for (let i = 0z; i < len(b) && n < len(buf); i += 1) {
		buf[n] = b[i];
		n += 1;
	};
	return n;
};

// Tag keeps printable non-space bytes; one word in the listing.
export fn bell(ses: size, data: []u8) u64 = {
	if (ses >= MAXSESSIONS) {
		return ~0u64;
	};
	const r = &records[ses];
	r.used = true;
	r.taglen = 0;
	for (let i = 0z; i < len(data) && r.taglen < TAGLEN; i += 1) {
		const ch = data[i];
		if (ch < 0x21 || ch > 0x7e) {
			break;
		};
		r.tag[r.taglen] = ch;
		r.taglen += 1;
	};
	r.gen += 1;
	return r.gen;
};

export fn generation(ses: size) u64 = {
	if (ses >= MAXSESSIONS) {
		return ~0u64;
	};
	return records[ses].gen;
};

// One record per line: session, tag, gen, generation. Untagged is "-".
export fn list(buf: []u8) size = {
	let n = 0z;
	for (let i = 0z; i < MAXSESSIONS; i += 1) {
		if (!records[i].used) {
			continue;
		};
		n += putn(buf[n..], i: u64);
		n += puts(buf[n..], " ");
		if (records[i].taglen == 0) {
			n += puts(buf[n..], "-");
		} else {
			for (let j = 0z; j < records[i].taglen; j += 1) {
				if (n < len(buf)) {
					buf[n] = records[i].tag[j];
					n += 1;
				};
			};
		};
		n += puts(buf[n..], " gen ");
		n += putn(buf[n..], records[i].gen);
		n += puts(buf[n..], "\n");
	};
	return n;
};

// Two bytes per character: session, then byte.
export fn putc(ch: u8, ses: size) void = {
	if (!watched || outcount + 2 > len(out)) {
		return;
	};
	out[outtail] = ses: u8;
	outtail = (outtail + 1) % MAXOUT;
	out[outtail] = ch;
	outtail = (outtail + 1) % MAXOUT;
	outcount += 2;
};

// /dev/sessionout: tagged output bytes.
export fn out_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	let k = 0z;
	for (k < n && k < len(buf) && outcount > 0) {
		buf[k] = out[outhead];
		outhead = (outhead + 1) % MAXOUT;
		outcount -= 1;
		k += 1;
	};
	return k;
};

let fresh = false;

export fn set_fresh() void = fresh = true;

export fn take_fresh() bool = {
	const was = fresh;
	fresh = false;
	return was;
};

// Reports only the thread and session numbers, no window state.
def MAXEXIT: size = 64;
let exitbuf: [MAXEXIT]u8 = [0...];
let exith: size = 0;
let exitt: size = 0;
let exitn: size = 0;

export fn exited(id: size, ses: size) void = {
	if (exitn + 2 > len(exitbuf)) {
		return;
	};
	exitbuf[exitt] = id: u8;
	exitt = (exitt + 1) % MAXEXIT;
	exitbuf[exitt] = ses: u8;
	exitt = (exitt + 1) % MAXEXIT;
	exitn += 2;
};

// /dev/sessionexit: pairs of thread and session numbers.
export fn exit_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	let k = 0z;
	for (k < n && k < len(buf) && exitn > 0) {
		buf[k] = exitbuf[exith];
		exith = (exith + 1) % MAXEXIT;
		exitn -= 1;
		k += 1;
	};
	return k;
};

// Binds a thread to a session for keystroke routing.
export fn bind(data: []u8, off: u64) size = {
	_ = off;
	if (len(data) < 2) {
		return 0;
	};
	sched_bind(data[0]: size, data[1]: size);
	return len(data);
};
