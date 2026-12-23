// reg - registry for programs built inside Bunix. No kernel or shell special case.

use lib;
use registry;
use rt;

def PATHSIZE: size = 512;
def CHUNK: size = 512;

let cmdline: [1024]u8 = [0...];

fn put(buf: []u8, at: *size, s: []u8) void = {
	for (let i = 0z; i < len(s) && *at < len(buf); i += 1) {
		buf[*at] = s[i];
		*at += 1;
	};
};

fn puts(buf: []u8, at: *size, s: str) void = {
	put(buf, at, *(&s: *[]u8));
};

fn say(s: []u8) void = {
	rt::write(s);
};

fn sayln(s: []u8) void = {
	rt::write(s);
	rt::println("");
};

fn eq(a: []u8, b: str) bool = {
	return lib::str_eq(a, *(&b: *[]u8));
};

fn space(c: u8) bool = {
	return c == (' ': u8) || c == ('\t': u8) || c == ('\n': u8);
};

fn ready() bool = {
	const why = registry::ready();
	if (len(why) > 0) {
		rt::print("reg: ");
		rt::println(why);
	};
	return len(why) == 0;
};

fn good_name(name: []u8) bool = {
	if (len(name) == 0 || len(name) > 31) {
		return false;
	};
	for (let i = 0z; i < len(name); i += 1) {
		const c = name[i];
		if (c == ('/': u8) || space(c)) {
			return false;
		};
	};
	return true;
};

fn is_elf(path: []u8) bool = {
	let head: [4]u8 = [0...];
	const n = rt::readat(*(&path: *str), 0, head[..]);
	if (n != 4 || head[0] != 0x7f || head[1] != ('E': u8)) {
		return false;
	};
	return head[2] == ('L': u8) && head[3] == ('F': u8);
};

fn copy_file(src: []u8, dst: []u8) bool = {
	const total = rt::filesize(*(&src: *str));
	if (total == 0) {
		return false;
	};
	if (rt::exists(*(&dst: *str))) {
		_ = rt::remove(*(&dst: *str));
	};
	if (!rt::create(*(&dst: *str))) {
		return false;
	};
	let buf: [CHUNK]u8 = [0...];
	let off = 0u64;
	for (off < total) {
		const n = rt::readat(*(&src: *str), off, buf[..]);
		if (n == 0) {
			break;
		};
		if (rt::appendto(*(&dst: *str), buf[..n]) != n) {
			return false;
		};
		off += n: u64;
	};
	return off == total;
};

fn app_path(name: []u8, buf: []u8) size = {
	let n = 0z;
	puts(buf, &n, registry::ROOT);
	puts(buf, &n, "/");
	put(buf, &n, name);
	return n;
};

fn packaged(name: []u8) bool = {
	let p: [PATHSIZE]u8 = [0...];
	let n = app_path(name, p[..]);
	puts(p[..], &n, "/manifest");
	const file = p[..n];
	if (!rt::exists(*(&file: *str))) {
		return false;
	};
	rt::println("reg: bnuy installed that, use bnuy to change it");
	return true;
};

fn add(name: []u8, image: []u8, source: []u8) void = {
	if (!good_name(name)) {
		rt::println("reg: bad name");
		return;
	};
	if (len(image) == 0 || image[0] != ('/': u8)) {
		rt::println("reg: the image path must be absolute");
		return;
	};
	if (!rt::exists(*(&image: *str)) || !is_elf(image)) {
		rt::println("reg: not an executable");
		return;
	};
	if (!ready() || packaged(name)) {
		return;
	};

	let dir: [PATHSIZE]u8 = [0...];
	const dl = app_path(name, dir[..]);
	if (!rt::exists(*(&dir[..dl]: *str))) {
		if (!rt::mkdir(*(&dir[..dl]: *str))) {
			rt::println("reg: cannot make the program directory");
			return;
		};
	};
	let target: [PATHSIZE]u8 = [0...];
	let tl = 0z;
	put(target[..], &tl, dir[..dl]);
	puts(target[..], &tl, "/");
	put(target[..], &tl, name);
	if (!copy_file(image, target[..tl])) {
		rt::println("reg: cannot copy the image");
		return;
	};

	const from = if (len(source) > 0) source else *(&"-": *[]u8);
	if (!registry::set(name, target[..tl], from)) {
		rt::println("reg: cannot write the registry");
		return;
	};
	rt::print("registered ");
	sayln(name);
};

fn list() void = {
	if (!ready()) {
		return;
	};
	const data = registry::text();
	if (len(data) == 0) {
		rt::println("reg: empty");
		return;
	};
	rt::write(data);
};

fn path(name: []u8) void = {
	if (!ready()) {
		return;
	};
	const p = registry::find(name);
	if (len(p) == 0) {
		rt::print("reg: not registered: ");
		sayln(name);
		return;
	};
	sayln(p);
};

fn remove(name: []u8) void = {
	if (!ready()) {
		return;
	};
	if (packaged(name)) {
		return;
	};
	if (!registry::drop(name)) {
		rt::println("reg: cannot write the registry");
		return;
	};
	let p: [PATHSIZE]u8 = [0...];
	const dl = app_path(name, p[..]);
	let n = dl;
	puts(p[..], &n, "/");
	put(p[..], &n, name);
	const image = p[..n];
	if (rt::exists(*(&image: *str)) && !rt::remove(*(&image: *str))) {
		rt::println("reg: cannot remove the image");
		return;
	};
	const dir = p[..dl];
	_ = rt::remove(*(&dir: *str));
	rt::print("removed ");
	sayln(name);
};

fn run(name: []u8, args: [][]u8) void = {
	if (!ready()) {
		return;
	};
	const p = registry::find(name);
	if (len(p) == 0) {
		rt::print("reg: not registered: ");
		sayln(name);
		return;
	};
	let at = 0z;
	put(cmdline[..], &at, p);
	for (let i = 0z; i < len(args); i += 1) {
		puts(cmdline[..], &at, " ");
		put(cmdline[..], &at, args[i]);
	};
	const pid = rt::spawn_shared(*(&cmdline[..at]: *str));
	if (pid == ~0u64) {
		rt::print("reg: cannot start ");
		sayln(name);
		return;
	};
	for (rt::alive(pid)) {
		rt::cop();
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n == 0 || eq(words[0], "list")) {
		list();
		return;
	};
	if (eq(words[0], "add")) {
		if (n < 3) {
			rt::println("usage: reg add <name> <image> [source]");
			return;
		};
		if (n > 3) {
			add(words[1], words[2], words[3]);
		} else {
			add(words[1], words[2], []);
		};
		return;
	};
	if (eq(words[0], "rm")) {
		if (n != 2) {
			rt::println("usage: reg rm <name>");
			return;
		};
		remove(words[1]);
		return;
	};
	if (eq(words[0], "path")) {
		if (n != 2) {
			rt::println("usage: reg path <name>");
			return;
		};
		path(words[1]);
		return;
	};
	if (eq(words[0], "run")) {
		if (n < 2) {
			rt::println("usage: reg run <name> [args...]");
			return;
		};
		run(words[1], words[2..n]);
		return;
	};
	rt::println("usage: reg [list|add|rm|path|run]");
};
