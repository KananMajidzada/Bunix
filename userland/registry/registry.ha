use lib;
use rt;

export def ROOT: str = "/mnt/apps";
def FILE: str = "/mnt/apps/registry";
def MAX: size = 4096;

let old: [MAX]u8 = [0...];
let new: [MAX]u8 = [0...];

fn bytes(s: str) []u8 = *(&s: *[]u8);

fn put(at: *size, b: []u8) bool = {
	if (len(b) > len(new) - *at) {
		return false;
	};
	for (let i = 0z; i < len(b); i += 1) {
		new[*at + i] = b[i];
	};
	*at += len(b);
	return true;
};

fn line_at(data: []u8, at: size) []u8 = {
	let end = at;
	for (end < len(data) && data[end] != '\n') {
		end += 1;
	};
	return data[at..end];
};

fn word(line: []u8, k: size) []u8 = {
	let at = 0z;
	for (let i = 0z; true; i += 1) {
		for (at < len(line) && line[at] <= ' ') {
			at += 1;
		};
		let end = at;
		for (end < len(line) && line[end] > ' ') {
			end += 1;
		};
		if (i == k) {
			return line[at..end];
		};
		at = end;
	};
};

export fn ready() str = {
	if (!rt::exists("/mnt")) {
		return "no disk";
	};
	if (!rt::exists(ROOT) && !rt::mkdir(ROOT)) {
		return "cannot make /mnt/apps";
	};
	if (!rt::isdir(ROOT)) {
		return "/mnt/apps is not a directory";
	};
	if (!rt::exists(FILE) && !rt::create(FILE)) {
		return "cannot make the registry";
	};
	return "";
};

export fn text() []u8 = old[..rt::readfile(FILE, old[..])];

export fn find(name: []u8) []u8 = {
	const data = text();
	for (let at = 0z; at < len(data)) {
		const line = line_at(data, at);
		if (lib::str_eq(word(line, 0), name)) {
			return word(line, 1);
		};
		at += len(line) + 1;
	};
	return [];
};

fn rewrite(name: []u8, path: []u8, source: []u8) bool = {
	const data = text();
	let n = 0z;
	let ok = true;
	for (let at = 0z; at < len(data)) {
		const line = line_at(data, at);
		if (len(line) > 0 && !lib::str_eq(word(line, 0), name)) {
			ok = ok && put(&n, line) && put(&n, bytes("\n"));
		};
		at += len(line) + 1;
	};
	if (len(path) > 0) {
		ok = ok && put(&n, name) && put(&n, bytes(" "))
			&& put(&n, path) && put(&n, bytes(" "))
			&& put(&n, source) && put(&n, bytes("\n"));
	};
	return ok && rt::writefile(FILE, new[..n]) == n;
};

export fn set(name: []u8, path: []u8, source: []u8) bool =
	rewrite(name, path, source);

export fn drop(name: []u8) bool = rewrite(name, [], []);
