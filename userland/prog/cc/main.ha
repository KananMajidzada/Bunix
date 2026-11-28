// cc - the compiler driver, an ordinary Bunix program.
//
// The compiler itself is /bin/tcc, another ordinary program. This driver only
// puts together the command line that links against Bunix's own headers and
// startup files, starts tcc in the caller's namespace, and waits for it. The
// shell runs this program just like any other; there is no compiler-shaped
// syscall or special path in the kernel.

use rt;
use lib;

def MAXLINE: size = 4096;

let line: [MAXLINE]u8 = [0...];

fn put(buf: []u8, at: *size, s: []u8) void = {
	for (let i = 0z; i < len(s) && *at < len(buf); i += 1) {
		buf[*at] = s[i];
		*at += 1;
	};
};

fn puts(buf: []u8, at: *size, s: str) void = {
	put(buf, at, *(&s: *[]u8));
};

fn spawn(line: []u8) void = {
	const pid = rt::spawn_shared(*(&line: *str));
	if (pid == ~0u64) {
		rt::println("cc: cannot start the compiler");
		return;
	};
	for (rt::alive(pid)) {
		rt::cop();
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	if (len(arg) == 0) {
		rt::println("usage: cc [-o outfile] file.c ...");
		return;
	};

	let words: [lib::MAXWORDS][]u8 = [[]...];
	const nwords = lib::split(arg, &words);
	if (nwords == 0) {
		rt::println("usage: cc [-o outfile] file.c ...");
		return;
	};

	let out: []u8 = *(&"a.out": *[]u8);
	let want_out = false;
	let sources: [lib::MAXWORDS][]u8 = [[]...];
	let nsrc = 0z;
	for (let i = 0z; i < nwords; i += 1) {
		const w = words[i];
		if (want_out) {
			out = w;
			want_out = false;
			continue;
		};
		if (lib::str_eq(w, *(&"-o": *[]u8))) {
			want_out = true;
			continue;
		};
		if (len(w) > 2 && w[0] == ('-': u8) && w[1] == ('o': u8)) {
			out = w[2..];
			continue;
		};
		sources[nsrc] = w;
		nsrc += 1;
	};
	if (want_out || nsrc == 0) {
		rt::println("cc: no input files");
		return;
	};

	// tcc links against our startup objects and library, and must not go
	// looking for a host system. The trailing space after the include path is
	// load bearing: without it the next token joins onto -I/usr/include.
	let at = 0z;
	puts(line[..], &at, "tcc -static -nostdlib -B/usr/lib -L/usr/lib -I/usr/include ");
	puts(line[..], &at, "-o ");
	put(line[..], &at, out);
	puts(line[..], &at, " ");
	for (let i = 0z; i < nsrc; i += 1) {
		put(line[..], &at, sources[i]);
		puts(line[..], &at, " ");
	};
	puts(line[..], &at, "/usr/lib/crt1.o /usr/lib/crti.o /usr/lib/libc.a /usr/lib/crtn.o");

	spawn(line[..at]);
	if (!rt::exists(*(&out: *str))) {
		rt::println("cc: no output file");
	};
};
