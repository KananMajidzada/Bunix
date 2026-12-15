use lib;
use posix;
use rt;

// Copies the input to the screen and to every named file at once. A pipe
// arrives as a trailing file argument (the shell appends its path), so when
// the last word names a file that exists and other words are present, that
// last word is the input and the rest are the outputs; otherwise the input
// is the keyboard.
let chunk: [4096]u8 = [0...];
let emptyb: [1]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let app = false;
	let outs: [lib::MAXWORDS][]u8 = [[]...];
	let nout = 0z;
	let inpath: []u8 = words[0][0..0];
	let have_in = false;
	for (let i = 0z; i < n; i += 1) {
		if (lib::str_eq(words[i], *(&"-a": *[]u8))) {
			app = true;
		} else {
			outs[nout] = words[i];
			nout += 1;
		};
	};
	if (nout >= 2 || (nout >= 1 && is_pipe(outs[nout - 1]))) {
		const last = outs[nout - 1];
		if (rt::exists(*(&last: *str)) || is_pipe(last)) {
			inpath = last;
			have_in = true;
			nout -= 1;
		};
	};
	if (!app) {
		// Empty each output first, so the appends below build the file
		// from scratch even when the input turns out to be empty.
		for (let i = 0z; i < nout; i += 1) {
			_ = rt::writefile(*(&outs[i]: *str), emptyb[..0]);
		};
	};
	let fd = posix::STDIN;
	if (have_in) {
		fd = posix::open(*(&inpath: *str), posix::O_RDONLY);
		if (fd < 0) {
			rt::print("tee: cannot open ");
			rt::println(*(&inpath: *str));
			rt::exit_with(1);
		};
	};
	for (true) {
		const k = posix::read(fd, chunk[..]);
		if (k == 0) {
			break;
		};
		rt::write(chunk[..k]);
		for (let i = 0z; i < nout; i += 1) {
			_ = rt::appendto(*(&outs[i]: *str), chunk[..k]);
		};
	};
	if (have_in) {
		posix::close(fd);
	};
};

fn is_pipe(name: []u8) bool = {
	return lib::has_prefix(name, *(&"/dev/pipe": *[]u8));
};
