// reg - a record of programs built inside Bunix.
//
// The kernel knows the images it was built with, but a program compiled by cc
// inside the machine is just an ELF in a directory. This program keeps a small
// manifest on the disk, copies a registered image under /mnt/apps, and starts
// it by name through the ordinary absolute-path loader. It is an ordinary
// program: no new syscall, no kernel table, and no shell special case.

use lib;
use rt;

def REGSIZE: size = 4096;
def PATHSIZE: size = 512;
def CHUNK: size = 512;

const ROOT: str = "/mnt/apps";
const REG: str = "/mnt/apps/registry";

let regbuf: [REGSIZE]u8 = [0...];
let outbuf: [REGSIZE]u8 = [0...];
let linebuf: [PATHSIZE + 64]u8 = [0...];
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

// The disk is the only place a registry can survive a reboot. A boot without
// one still has the program; it simply has nowhere to keep the record.
fn ready() bool = {
	if (!rt::exists("/mnt")) {
		rt::println("reg: no disk");
		return false;
	};
	if (!rt::exists(ROOT)) {
		if (!rt::mkdir(ROOT)) {
			rt::println("reg: cannot make /mnt/apps");
			return false;
		};
	} else if (!rt::isdir(ROOT)) {
		rt::println("reg: /mnt/apps is not a directory");
		return false;
	};
	if (!rt::exists(REG)) {
		if (!rt::create(REG)) {
			rt::println("reg: cannot make the registry");
			return false;
		};
	};
	return true;
};

fn readreg() []u8 = {
	const n = rt::readfile(REG, regbuf[..]);
	return regbuf[..n];
};

fn fields(line: []u8, out: *[3][]u8) size = {
	let n = 0z;
	let i = 0z;
	for (i < len(line) && n < len(out)) {
		for (i < len(line) && space(line[i])) {
			i += 1;
		};
		if (i >= len(line)) {
			break;
		};
		const start = i;
		for (i < len(line) && !space(line[i])) {
			i += 1;
		};
		out[n] = line[start..i];
		n += 1;
	};
	return n;
};

// Copies the second field of the named entry into the given buffer and returns
// its length. Zero means the name is not in the registry.
fn find_entry(data: []u8, name: []u8, dest: []u8) size = {
	let start = 0z;
	for (let i = 0z; i <= len(data); i += 1) {
		if (i == len(data) || data[i] == ('\n': u8)) {
			const line = data[start..i];
			let f: [3][]u8 = [[]...];
			const n = fields(line, &f);
			if (n > 1 && lib::str_eq(f[0], name)) {
				let k = 0z;
				put(dest, &k, f[1]);
				return k;
			};
			start = i + 1;
		};
	};
	return 0;
};

// Writes the registry again with the named entry replaced by the given line.
// An empty line removes it. Nothing else in the file is inferred or changed.
fn rewrite(name: []u8, replacement: []u8) bool = {
	const old = readreg();
	let n = 0z;
	let start = 0z;
	for (let i = 0z; i <= len(old); i += 1) {
		if (i == len(old) || old[i] == ('\n': u8)) {
			const line = old[start..i];
			let f: [3][]u8 = [[]...];
			const nf = fields(line, &f);
			if (!(nf > 0 && lib::str_eq(f[0], name))) {
				put(outbuf[..], &n, line);
				if (n > 0 && n < len(outbuf)) {
					outbuf[n] = ('\n': u8);
					n += 1;
				};
			};
			start = i + 1;
		};
	};
	if (len(replacement) > 0) {
		put(outbuf[..], &n, replacement);
		if (n < len(outbuf)) {
			outbuf[n] = ('\n': u8);
			n += 1;
		};
	};
	return rt::writefile(REG, outbuf[..n]) == n;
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
	puts(buf, &n, ROOT);
	puts(buf, &n, "/");
	put(buf, &n, name);
	return n;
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
	if (!ready()) {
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

	let n = 0z;
	put(linebuf[..], &n, name);
	puts(linebuf[..], &n, " ");
	put(linebuf[..], &n, target[..tl]);
	puts(linebuf[..], &n, " ");
	if (len(source) > 0) {
		put(linebuf[..], &n, source);
	} else {
		puts(linebuf[..], &n, "-");
	};
	if (!rewrite(name, linebuf[..n])) {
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
	const data = readreg();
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
	let p: [PATHSIZE]u8 = [0...];
	const n = find_entry(readreg(), name, p[..]);
	if (n == 0) {
		rt::print("reg: not registered: ");
		sayln(name);
		return;
	};
	sayln(p[..n]);
};

fn remove(name: []u8) void = {
	if (!ready()) {
		return;
	};
	if (!rewrite(name, [])) {
		rt::println("reg: cannot write the registry");
		return;
	};
	rt::print("removed ");
	sayln(name);
};

fn run(name: []u8, args: [][]u8) void = {
	if (!ready()) {
		return;
	};
	let p: [PATHSIZE]u8 = [0...];
	const n = find_entry(readreg(), name, p[..]);
	if (n == 0) {
		rt::print("reg: not registered: ");
		sayln(name);
		return;
	};
	let at = 0z;
	put(cmdline[..], &at, p[..n]);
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
