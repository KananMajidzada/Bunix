use lib;

export def MAXURL: size = 1024;

export type parts = struct {
	secure: bool,
	authority: []u8,
	host: []u8,
	port: u64,
	path: []u8,
};

fn bytes(s: str) []u8 = *(&s: *[]u8);

fn lower(c: u8) u8 = if (c >= 'A' && c <= 'Z') c + 32 else c;

fn starts(b: []u8, p: str) bool = {
	const q = bytes(p);
	if (len(b) < len(q)) {
		return false;
	};
	for (let i = 0z; i < len(q); i += 1) {
		if (lower(b[i]) != q[i]) {
			return false;
		};
	};
	return true;
};

fn find(b: []u8, set: str) size = {
	const q = bytes(set);
	for (let i = 0z; i < len(b); i += 1) {
		for (let k = 0z; k < len(q); k += 1) {
			if (b[i] == q[k]) {
				return i;
			};
		};
	};
	return len(b);
};

export fn split(url: []u8, u: *parts) bool = {
	let rest = url;
	if (starts(rest, "https://")) {
		u.secure = true;
		rest = rest[8..];
	} else if (starts(rest, "http://")) {
		u.secure = false;
		rest = rest[7..];
	} else {
		return false;
	};
	const end = find(rest, "/?#");
	u.authority = rest[..end];
	u.path = rest[end..];
	const colon = find(u.authority, ":");
	u.host = u.authority[..colon];
	u.port = if (u.secure) 443 else 80;
	if (len(u.host) == 0 || len(u.host) > 253) {
		return false;
	};
	for (let i = 0z; i < len(u.host); i += 1) {
		const c = lower(u.host[i]);
		if (!(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9')
				&& c != '.' && c != '-' && c != '_') {
			return false;
		};
	};
	if (colon + 1 < len(u.authority)) {
		const digits = u.authority[colon + 1..];
		if (len(digits) > 5 || lib::number(digits, &u.port) != len(digits)
				|| u.port == 0 || u.port > 65535) {
			return false;
		};
	};
	return true;
};

type sink = struct {
	out: []u8,
	n: size,
	full: bool,
};

fn add(s: *sink, c: u8) void = {
	if (s.n < len(s.out)) {
		s.out[s.n] = c;
		s.n += 1;
	} else {
		s.full = true;
	};
};

fn add_all(s: *sink, b: []u8) void = {
	for (let i = 0z; i < len(b); i += 1) {
		add(s, b[i]);
	};
};

fn add_escaped(s: *sink, b: []u8) void = {
	const hex = bytes("0123456789ABCDEF");
	for (let i = 0z; i < len(b); i += 1) {
		const c = b[i];
		if (c == '\n' || c == '\r' || c == '\t') {
			continue;
		};
		if (c > ' ' && c < 0x7F && c != '"' && c != '<' && c != '>') {
			add(s, c);
			continue;
		};
		add(s, '%');
		add(s, hex[c >> 4]);
		add(s, hex[c & 15]);
	};
};

fn add_path(s: *sink, path: []u8) void = {
	const root = s.n;
	const end = find(path, "?");
	let i = 0z;
	for (i < end) {
		i += 1;
		const n = find(path[i..end], "/");
		const seg = path[i..i + n];
		i += n;
		const up = lib::str_eq(seg, bytes(".."));
		if (up) {
			for (s.n > root) {
				s.n -= 1;
				if (s.out[s.n] == '/') {
					break;
				};
			};
		};
		if (up || lib::str_eq(seg, bytes("."))) {
			if (i >= end) {
				add(s, '/');
			};
			continue;
		};
		add(s, '/');
		add_escaped(s, seg);
	};
	if (s.n == root) {
		add(s, '/');
	};
	add_escaped(s, path[end..]);
};

export fn secure(url: []u8) bool = starts(url, "https://");

fn trim(b: []u8) []u8 = {
	let r = b;
	for (len(r) > 0 && r[0] <= ' ') {
		r = r[1..];
	};
	for (len(r) > 0 && r[len(r) - 1] <= ' ') {
		r = r[..len(r) - 1];
	};
	return r;
};

fn clean(url: []u8, out: []u8) size = {
	let u = parts { ... };
	if (!split(url, &u)) {
		return 0;
	};
	let s = sink { out = out, ... };
	add_all(&s, bytes(if (u.secure) "https://" else "http://"));
	add_all(&s, u.authority);
	add_path(&s, u.path[..find(u.path, "#")]);
	return if (s.full) 0 else s.n;
};

export fn join(base: []u8, ref: []u8, out: []u8) size = {
	let r = trim(ref);
	r = r[..find(r, "#")];
	const mark = find(r, ":/?");
	if (mark < len(r) && r[mark] == ':') {
		return clean(r, out);
	};
	let u = parts { ... };
	if (!split(base, &u)) {
		return 0;
	};
	let tmp: [2 * MAXURL]u8 = [0...];
	let s = sink { out = tmp, ... };
	add_all(&s, bytes(if (u.secure) "https:" else "http:"));
	if (!starts(r, "//")) {
		add_all(&s, bytes("//"));
		add_all(&s, u.authority);
		const path = u.path[..find(u.path, "?#")];
		if (len(r) == 0) {
			add_all(&s, u.path);
		} else if (r[0] == '?') {
			add_all(&s, path);
		} else if (r[0] != '/') {
			let dir = len(path);
			for (dir > 0 && path[dir - 1] != '/') {
				dir -= 1;
			};
			add_all(&s, path[..dir]);
			if (dir == 0) {
				add(&s, '/');
			};
		};
	};
	add_all(&s, r);
	return if (s.full) 0 else clean(tmp[..s.n], out);
};

export fn typed(text: []u8, out: []u8) size = {
	const t = trim(text);
	if (starts(t, "http://") || starts(t, "https://")) {
		return clean(t, out);
	};
	let tmp: [MAXURL]u8 = [0...];
	let s = sink { out = tmp, ... };
	add_all(&s, bytes("http://"));
	add_all(&s, t);
	return if (s.full) 0 else clean(tmp[..s.n], out);
};
