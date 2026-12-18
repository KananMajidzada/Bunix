use console;

// Boot configuration, parsed from key=value text. Sources in priority
// order: multiboot module (-initrd bunix.cfg), then /bunix.cfg on disk,
// with multiboot cmdline handled separately in main. Zero width/height
// means "auto" (keep the loader's mode). Everything is a file: the same
// settings are readable and writable through /dev/cfg.

let cfg_w = 0u32;
let cfg_h = 0u32;
let set_w = false;
let set_h = false;

let hostbuf: [64]u8 = [0...];
let hostlen: size = 0;
let hostset = false;

let wmbuf: [64]u8 = [0...];
let wmlen: size = 0;
let wmset = false;

let shellbuf: [64]u8 = [0...];
let shelllen: size = 0;
let shellset = false;

let tuxbuf: [8]u8 = [0...];
let tuxlen: size = 0;
let tuxset = false;

let editbuf: [64]u8 = [0...];
let editlen: size = 0;
let editsset = false;

fn eq(a: []u8, b: str) bool = {
	const w = *(&b: *[]u8);
	if (len(a) != len(w)) {
		return false;
	};
	for (let i = 0z; i < len(a); i += 1) {
		if (a[i] != w[i]) {
			return false;
		};
	};
	return true;
};

fn trim(v: []u8) []u8 = {
	let s = v;
	for (len(s) > 0 && (s[0] == (' ': u8) || s[0] == ('\t': u8)
			|| s[0] == ('\r': u8))) {
		s = s[1..];
	};
	for (len(s) > 0 && (s[len(s) - 1] == (' ': u8)
			|| s[len(s) - 1] == ('\t': u8)
			|| s[len(s) - 1] == ('\r': u8))) {
		s = s[..len(s) - 1];
	};
	if (len(s) >= 2 && s[0] == ('"': u8) && s[len(s) - 1] == ('"': u8)) {
		s = s[1..len(s) - 1];
	};
	return s;
};

fn parse_u32(v: []u8) u32 = {
	let n = 0u32;
	for (let i = 0z; i < len(v); i += 1) {
		if (v[i] < ('0': u8) || v[i] > ('9': u8)) {
			return 0;
		};
		n = n * 10 + ((v[i] - ('0': u8)): u32);
	};
	return n;
};

fn copy_str(dst: []u8, src: []u8) size = {
	let n = len(src);
	if (n > len(dst)) {
		n = len(dst);
	};
	for (let i = 0z; i < n; i += 1) {
		dst[i] = src[i];
	};
	return n;
};

fn apply(key: []u8, val: []u8, override: bool) void = {
	if (eq(key, "width")) {
		if (override || !set_w) {
			cfg_w = parse_u32(val);
			set_w = true;
		};
	} else if (eq(key, "height")) {
		if (override || !set_h) {
			cfg_h = parse_u32(val);
			set_h = true;
		};
	} else if (eq(key, "resolution")) {
		let x = 0z;
		for (x < len(val) && val[x] != ('x': u8)) {
			x += 1;
		};
		if (x < len(val)) {
			apply(*(&"width": *[]u8), val[..x], override);
			apply(*(&"height": *[]u8), val[x + 1..], override);
		};
	} else if (eq(key, "hostname")) {
		if ((override || !hostset) && len(val) > 0) {
			hostlen = copy_str(hostbuf[..], val);
			hostset = true;
		};
	} else if (eq(key, "wm")) {
		if ((override || !wmset) && len(val) > 0) {
			wmlen = copy_str(wmbuf[..], val);
			wmset = true;
		};
	} else if (eq(key, "shell")) {
		if ((override || !shellset) && len(val) > 0) {
			shelllen = copy_str(shellbuf[..], val);
			shellset = true;
		};
	} else if (eq(key, "editor")) {
		if ((override || !editsset) && len(val) > 0) {
			editlen = copy_str(editbuf[..], val);
			editsset = true;
		};
	} else if (eq(key, "tuxbun")) {
		if ((override || !tuxset) && len(val) > 0) {
			tuxlen = copy_str(tuxbuf[..], val);
			tuxset = true;
		};
	};
};

// Parses key=value lines. With override false, keys already set by a
// higher-priority source are left alone.
export fn config_parse(data: []u8, override: bool) void = {
	let at = 0z;
	for (at <= len(data)) {
		let end = at;
		for (end < len(data) && data[end] != ('\n': u8)) {
			end += 1;
		};
		const line = trim(data[at..end]);
		if (len(line) > 0 && line[0] != ('#': u8)) {
			let e = 0z;
			for (e < len(line) && line[e] != ('=': u8)) {
				e += 1;
			};
			if (e < len(line)) {
				apply(trim(line[..e]), trim(line[e + 1..]), override);
			};
		};
		if (end >= len(data)) {
			break;
		};
		at = end + 1;
	};
};

export fn config_width() u32 = cfg_w;
export fn config_height() u32 = cfg_h;

export fn config_hostname() []u8 = {
	if (hostlen == 0) {
		const d = "bunix";
		return *(&d: *[]u8);
	};
	return hostbuf[..hostlen];
};

export fn config_wm() []u8 = wmbuf[..wmlen];

export fn config_shell() []u8 = {
	if (shelllen == 0) {
		const d = "/bin/sh";
		return *(&d: *[]u8);
	};
	return shellbuf[..shelllen];
};

export fn config_editor() []u8 = {
	if (editlen == 0) {
		const d = "mei";
		return *(&d: *[]u8);
	};
	return editbuf[..editlen];
};

export fn config_tuxbun() []u8 = {
	if (tuxlen == 0) {
		const d = "1";
		return *(&d: *[]u8);
	};
	return tuxbuf[..tuxlen];
};

export fn config_tuxbun_enabled() bool = {
	if (tuxlen == 0) {
		return true;
	};
	return tuxbuf[0] == ('1': u8);
};

fn put_str(buf: []u8, at: *size, s: str) void = {
	const b = *(&s: *[]u8);
	for (let i = 0z; i < len(b) && *at < len(buf); i += 1) {
		buf[*at] = b[i];
		*at += 1;
	};
};

fn put_bytes(buf: []u8, at: *size, s: []u8) void = {
	for (let i = 0z; i < len(s) && *at < len(buf); i += 1) {
		buf[*at] = s[i];
		*at += 1;
	};
};

fn put_u32(buf: []u8, at: *size, v: u32) void = {
	let tmp: [10]u8 = [0...];
	let n = 0z;
	let x = v;
	if (x == 0) {
		tmp[0] = ('0': u8);
		n = 1;
	};
	for (x != 0) {
		tmp[n] = ('0': u8) + ((x % 10): u8);
		n += 1;
		x /= 10;
	};
	for (let i = 0z; i < n && *at < len(buf); i += 1) {
		buf[*at] = tmp[n - 1 - i];
		*at += 1;
	};
};

// The effective configuration as key=value text (what /dev/cfg reads).
export fn config_text(buf: []u8) size = {
	let at = 0z;
	put_str(buf, &at, "width=");
	put_u32(buf, &at, cfg_w);
	put_str(buf, &at, "\nheight=");
	put_u32(buf, &at, cfg_h);
	put_str(buf, &at, "\nhostname=");
	put_bytes(buf, &at, config_hostname());
	put_str(buf, &at, "\nwm=");
	put_bytes(buf, &at, config_wm());
	put_str(buf, &at, "\nshell=");
	put_bytes(buf, &at, config_shell());
	put_str(buf, &at, "\neditor=");
	put_bytes(buf, &at, config_editor());
	put_str(buf, &at, "\ntuxbun=");
	put_bytes(buf, &at, config_tuxbun());
	put_str(buf, &at, "\n");
	return at;
};

// /dev/cfg read side: same text, with an offset like other /dev files.
export fn config_read(buf: []u8, off: u64, n: size) size = {
	let tmp: [256]u8 = [0...];
	const total = config_text(tmp[..]);
	if ((off: size) >= total) {
		return 0;
	};
	let room = n;
	if (room > len(buf)) {
		room = len(buf);
	};
	let k = 0z;
	for (k < room && (off: size) + k < total) {
		buf[k] = tmp[(off: size) + k];
		k += 1;
	};
	return k;
};

// /dev/cfg write side: parse key=value lines and update the settings.
// Resolution changes apply on the next boot; hostname/wm take effect
// for the next reader (the wm is chosen later in boot).
export fn config_write(data: []u8, off: u64) size = {
	_ = off;
	config_parse(data, true);
	return len(data);
};

export fn config_print() void = {
	let tmp: [256]u8 = [0...];
	const n = config_text(tmp[..]);
	for (let i = 0z; i < n; i += 1) {
		console::putc(tmp[i]);
	};
};
