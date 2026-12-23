use lib;

def MAXFILES: size = 16;

type file = struct {
	name: []u8,
	bytes: u64,
	sum: [32]u8,
};

type manifest = struct {
	name: []u8,
	version: []u8,
	arch: []u8,
	abi: u64,
	exec: []u8,
	about: []u8,
	needs: []u8,
	files: [MAXFILES]file,
	nfiles: size,
};

fn eq(a: []u8, b: str) bool = lib::str_eq(a, *(&b: *[]u8));

fn text_of(b: []u8) str = *(&b: *str);

fn pop_line(text: *[]u8) []u8 = {
	let n = 0z;
	for (n < len(text) && text[n] != '\n') {
		n += 1;
	};
	const line = text[..n];
	*text = if (n < len(text)) text[n + 1..] else text[n..];
	return line;
};

fn pop_word(line: *[]u8) []u8 = {
	let at = 0z;
	for (at < len(line) && line[at] == ' ') {
		at += 1;
	};
	let end = at;
	for (end < len(line) && line[end] != ' ') {
		end += 1;
	};
	const word = line[at..end];
	for (end < len(line) && line[end] == ' ') {
		end += 1;
	};
	*line = line[end..];
	return word;
};

fn plain(b: []u8) bool = {
	for (let i = 0z; i < len(b); i += 1) {
		if (b[i] < ' ' || b[i] == 0x7F) {
			return false;
		};
	};
	return true;
};

fn good_name(b: []u8) bool = {
	if (len(b) == 0 || len(b) > 27 || b[0] == '.' || b[0] == '-') {
		return false;
	};
	for (let i = 0z; i < len(b); i += 1) {
		const c = b[i];
		if (!(c >= 'a' && c <= 'z') && !(c >= 'A' && c <= 'Z')
				&& !(c >= '0' && c <= '9') && c != '.' && c != '-'
				&& c != '_' && c != '+') {
			return false;
		};
	};
	return true;
};

fn number(b: []u8, v: *u64) bool =
	len(b) < 16 && len(b) > 0 && lib::number(b, v) == len(b);

fn hex_sum(b: []u8, out: *[32]u8) bool = {
	if (len(b) != 64) {
		return false;
	};
	for (let i = 0z; i < 64; i += 1) {
		const c = b[i];
		const d = if (c >= '0' && c <= '9') c - '0'
			else if (c >= 'a' && c <= 'f') c - 'a' + 10
			else return false;
		out[i / 2] = out[i / 2] << 4 | d;
	};
	return true;
};

fn parse_file(m: *manifest, rest: []u8) bool = {
	let line = rest;
	if (m.nfiles == MAXFILES) {
		return false;
	};
	const f = &m.files[m.nfiles];
	f.name = pop_word(&line);
	const bytes = pop_word(&line);
	const sum = pop_word(&line);
	if (!good_name(f.name) || eq(f.name, "manifest")
			|| !number(bytes, &f.bytes) || f.bytes == 0
			|| !hex_sum(sum, &f.sum) || len(line) > 0) {
		return false;
	};
	for (let i = 0z; i < m.nfiles; i += 1) {
		if (lib::str_eq(m.files[i].name, f.name)) {
			return false;
		};
	};
	m.nfiles += 1;
	return true;
};

fn parse(text: []u8, m: *manifest) bool = {
	*m = manifest { ... };
	let rest = text;
	for (len(rest) > 0) {
		let line = pop_line(&rest);
		if (!plain(line)) {
			return false;
		};
		const key = pop_word(&line);
		if (len(key) == 0) {
			continue;
		};
		if (eq(key, "name")) {
			m.name = line;
		} else if (eq(key, "version")) {
			m.version = line;
		} else if (eq(key, "arch")) {
			m.arch = line;
		} else if (eq(key, "exec")) {
			m.exec = line;
		} else if (eq(key, "about")) {
			m.about = line;
		} else if (eq(key, "needs")) {
			m.needs = line;
		} else if (eq(key, "abi")) {
			if (!number(line, &m.abi)) {
				return false;
			};
		} else if (!eq(key, "file") || !parse_file(m, line)) {
			return false;
		};
	};
	let found = false;
	for (let i = 0z; i < m.nfiles; i += 1) {
		const f = &m.files[i];
		if (lib::str_eq(f.name, m.exec)) {
			found = true;
		} else if (lib::str_eq(f.name, m.name)) {
			return false;
		};
	};
	return found && good_name(m.name) && good_name(m.version);
};

fn segment(b: []u8, at: *size, v: *u64) void = {
	*v = 0;
	for (*at < len(b) && b[*at] >= '0' && b[*at] <= '9') {
		*v = *v * 10 + (b[*at] - '0');
		*at += 1;
	};
};

fn newer(a: []u8, b: []u8) bool = {
	let i = 0z;
	let j = 0z;
	for (i < len(a) || j < len(b)) {
		let x = 0u64;
		let y = 0u64;
		segment(a, &i, &x);
		segment(b, &j, &y);
		if (x != y) {
			return x > y;
		};
		const c = if (i < len(a)) a[i] else 0u8;
		const d = if (j < len(b)) b[j] else 0u8;
		if (c != d) {
			return c > d;
		};
		i += 1;
		j += 1;
	};
	return false;
};
