use lib;
use posix;
use rt;

// A pager. The file is held whole in memory and its line starts are indexed
// once, so moving is just choosing a new first line. Twenty-two lines are
// shown at a time; space and j (or Enter) move down, b and k move up, and q
// quits. Long lines are cut at the edge of the screen rather than wrapped.
let buf: [65536]u8 = [0...];
let starts: [4096]size = [0...];
let nlines = 0z;
let flen = 0z;

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n >= 1) {
		const fd = posix::open(*(&words[0]: *str), posix::O_RDONLY);
		if (fd < 0) {
			rt::print("less: cannot open ");
			rt::println(*(&words[0]: *str));
			rt::exit_with(1);
		};
		for (flen < len(buf)) {
			const k = posix::read(fd, buf[flen..]);
			if (k == 0) {
				break;
			};
			flen += k;
		};
		posix::close(fd);
	} else {
		// With no file the input is read a line at a time from the
		// keyboard (a pipe from the shell arrives as a file argument).
		for (flen < len(buf)) {
			const k = posix::read(posix::STDIN, buf[flen..]);
			if (k == 0) {
				break;
			};
			flen += k;
		};
	};
	index_lines();
	let top = 0z;
	print_page(top);
	for (true) {
		rt::print("-");
		const c = rt::getchar();
		if (c == ('q': u8) || c == (3: u8)) {
			rt::println("");
			return;
		} else if (c == (' ': u8)) {
			top = clamp(top + 22);
		} else if (c == ('b': u8)) {
			if (top >= 22) {
				top -= 22;
			} else {
				top = 0;
			};
		} else if (c == ('\n': u8) || c == ('j': u8)) {
			top = clamp(top + 1);
		} else if (c == ('k': u8)) {
			if (top > 0) {
				top -= 1;
			};
		} else {
			continue;
		};
		print_page(top);
	};
};

// Records where each line starts. A trailing newline does not invent an
// extra empty line after it.
fn index_lines() void = {
	nlines = 0;
	if (flen == 0) {
		return;
	};
	starts[0] = 0;
	nlines = 1;
	for (let i = 0z; i < flen; i += 1) {
		if (buf[i] == ('\n': u8) && i + 1 < flen && nlines < len(starts)) {
			starts[nlines] = i + 1;
			nlines += 1;
		};
	};
};

// The furthest the first shown line may be, so a full page is shown
// whenever the file has one.
fn clamp(top: size) size = {
	let maxtop = 0z;
	if (nlines > 22) {
		maxtop = nlines - 22;
	};
	if (top > maxtop) {
		return maxtop;
	};
	return top;
};

// Prints the page starting at the given line, each line cut at 79 columns
// and ended with a newline of its own.
fn print_page(top: size) void = {
	rt::println("");
	for (let li = top; li < nlines && li < top + 22; li += 1) {
		const s = starts[li];
		let e = s;
		for (e < flen && buf[e] != ('\n': u8)) {
			e += 1;
		};
		let cut = e;
		if (cut - s > 79) {
			cut = s + 79;
		};
		rt::write(buf[s..cut]);
		rt::println("");
	};
};
