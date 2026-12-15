use lib;
use posix;
use rt;

// A tiny stream editor. Scripts come from -e options or as the first word,
// and operations are separated by ';'. An operation may carry an address in
// front of it: a line number, a range of lines, or a /text/ that the line
// must contain. The operations are s (substitute), y (transliterate), d
// (delete the line) and p (print the line). Matching is a literal substring
// search, except that ".*" in the old text of an s matches any run of
// characters. Files are held whole in a fixed buffer, so a file bigger than
// that is cut short.

let filebuf: [65536]u8 = [0...];
let workbuf: [8192]u8 = [0...];
let altbuf: [8192]u8 = [0...];
let chunkbuf: [4096]u8 = [0...];
let olddec: [1024]u8 = [0...];
let newdec: [1024]u8 = [0...];
let addrdec: [512]u8 = [0...];
let fromdec: [256]u8 = [0...];
let todec: [256]u8 = [0...];
let scripts: [8][]u8 = [[]...];
let nscripts = 0z;
let quiet = false;
let failed = false;
let wlen = 0z;
let addrn = 0z;
let lineno: u64 = 0;

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let i = 0z;
	for (i < n) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-n": *[]u8))) {
			quiet = true;
			i += 1;
		} else if (lib::str_eq(w, *(&"-e": *[]u8))) {
			if (i + 1 >= n) {
				rt::println("usage: sed [-n] -e script [-e script]... [file...]");
				rt::exit_with(1);
			};
			add_script(words[i + 1]);
			i += 2;
		} else if (len(w) > 2 && w[0] == ('-': u8) && w[1] == ('e': u8)) {
			add_script(w[2..]);
			i += 1;
		} else {
			break;
		};
	};
	if (nscripts == 0) {
		if (i >= n) {
			rt::println("usage: sed [-n] -e script [-e script]... [file...]");
			rt::exit_with(1);
		};
		add_script(words[i]);
		i += 1;
	};
	if (i >= n) {
		// No files: the lines are read from the keyboard, one per read.
		for (true) {
			let k = posix::read(posix::STDIN, chunkbuf[..]);
			if (k == 0) {
				break;
			};
			if (k > 0 && chunkbuf[k - 1] == ('\n': u8)) {
				k -= 1;
			};
			process_line(chunkbuf[..k]);
		};
	} else {
		for (i < n) {
			process_file(words[i]);
			i += 1;
		};
	};
	if (failed) {
		rt::exit_with(1);
	};
};

fn add_script(s: []u8) void = {
	if (nscripts >= len(scripts)) {
		rt::println("sed: too many scripts");
		rt::exit_with(1);
	};
	scripts[nscripts] = s;
	nscripts += 1;
};

// Reads one file whole and runs every line through the scripts.
fn process_file(path: []u8) void = {
	const fd = posix::open(*(&path: *str), posix::O_RDONLY);
	if (fd < 0) {
		rt::print("sed: cannot open ");
		rt::println(*(&path: *str));
		failed = true;
		return;
	};
	let flen = 0z;
	for (flen < len(filebuf)) {
		const k = posix::read(fd, filebuf[flen..]);
		if (k == 0) {
			break;
		};
		flen += k;
	};
	posix::close(fd);
	lineno = 0;
	let start = 0z;
	for (let i = 0z; i <= flen; i += 1) {
		if (i == flen || filebuf[i] == ('\n': u8)) {
			if (i == flen && start == flen) {
				break;
			};
			process_line(filebuf[start..i]);
			start = i + 1;
		};
	};
};

// Runs one line through every script. A delete ends the cycle early, so
// later scripts never see the line; without -n a surviving line is printed
// once at the end, on top of anything a p already printed.
fn process_line(line: []u8) void = {
	lineno += 1;
	wlen = len(line);
	if (wlen > len(workbuf)) {
		wlen = len(workbuf);
	};
	for (let i = 0z; i < wlen; i += 1) {
		workbuf[i] = line[i];
	};
	let deleted = false;
	for (let s = 0z; s < nscripts; s += 1) {
		if (apply_script(scripts[s])) {
			deleted = true;
			break;
		};
	};
	if (!deleted && !quiet) {
		rt::write(workbuf[..wlen]);
		rt::println("");
	};
};

// Parses and applies one script to the current line. Returns true when a d
// fired. The address is worked out first, then the operation; pieces of an
// s or y are still parsed when the address does not match, so the cursor
// lands in the right place either way.
fn apply_script(script: []u8) bool = {
	let pos = 0z;
	for (pos < len(script)) {
		for (pos < len(script) && (script[pos] == (';': u8)
				|| script[pos] == (' ': u8) || script[pos] == ('\t': u8))) {
			pos += 1;
		};
		if (pos >= len(script)) {
			break;
		};
		let akind = 0;
		let a1: u64 = 0;
		let a2: u64 = 0;
		addrn = 0;
		if (script[pos] >= ('0': u8) && script[pos] <= ('9': u8)) {
			pos += lib::number(script[pos..], &a1);
			if (pos < len(script) && script[pos] == (',': u8)) {
				pos += 1;
				akind = 2;
				a2 = ~0u64;
				if (pos < len(script) && script[pos] >= ('0': u8)
						&& script[pos] <= ('9': u8)) {
					pos += lib::number(script[pos..], &a2);
				};
			} else {
				akind = 1;
			};
		} else if (script[pos] == ('/': u8)) {
			pos += 1;
			const txt = decode_part(script, &pos, addrdec[..], false);
			addrn = len(txt);
			akind = 3;
		};
		if (pos >= len(script)) {
			break;
		};
		let addr_ok = true;
		if (akind == 1) {
			addr_ok = lineno == a1;
		} else if (akind == 2) {
			addr_ok = lineno >= a1 && lineno <= a2;
		} else if (akind == 3) {
			addr_ok = lib::contains(workbuf[..wlen], addrdec[..addrn]);
		};
		const op = script[pos];
		if (op == ('s': u8)) {
			pos += 1;
			if (pos < len(script) && script[pos] == ('/': u8)) {
				pos += 1;
			};
			const old = decode_part(script, &pos, olddec[..], false);
			const new = decode_part(script, &pos, newdec[..], true);
			let glob = false;
			for (pos < len(script) && script[pos] == ('g': u8)) {
				glob = true;
				pos += 1;
			};
			if (addr_ok) {
				do_sub(old, new, glob);
			};
		} else if (op == ('y': u8)) {
			pos += 1;
			if (pos < len(script) && script[pos] == ('/': u8)) {
				pos += 1;
			};
			const from = decode_part(script, &pos, fromdec[..], false);
			const to = decode_part(script, &pos, todec[..], false);
			if (addr_ok) {
				for (let i = 0z; i < wlen; i += 1) {
					for (let j = 0z; j < len(from) && j < len(to); j += 1) {
						if (workbuf[i] == from[j]) {
							workbuf[i] = to[j];
						};
					};
				};
			};
		} else if (op == ('d': u8)) {
			pos += 1;
			if (addr_ok) {
				return true;
			};
		} else if (op == ('p': u8)) {
			pos += 1;
			if (addr_ok) {
				rt::write(workbuf[..wlen]);
				rt::println("");
			};
		} else {
			// An unrecognised operation is skipped one byte at a time so
			// that one bad character does not wedge the whole script.
			pos += 1;
		};
	};
	return false;
};

// Reads one slash-delimited piece of a script, turning \n, \t and \r into
// the real characters. In the new text of an s, \& becomes a sentinel byte
// (1) so that a plain & can still mean "the whole match" when it is
// expanded later.
fn decode_part(script: []u8, pos: *size, dst: []u8, in_new: bool) []u8 = {
	let n = 0z;
	let i = *pos;
	for (i < len(script)) {
		let c = script[i];
		if (c == ('/': u8)) {
			i += 1;
			break;
		};
		if (c == ('\\': u8) && i + 1 < len(script)) {
			i += 1;
			c = script[i];
			if (c == ('n': u8)) {
				c = ('\n': u8);
			} else if (c == ('t': u8)) {
				c = ('\t': u8);
			} else if (c == ('r': u8)) {
				c = ('\r': u8);
			} else if (c == ('&': u8) && in_new) {
				c = (1: u8);
			};
		};
		if (n < len(dst)) {
			dst[n] = c;
			n += 1;
		};
		i += 1;
	};
	*pos = i;
	return dst[..n];
};

fn put_alt(c: u8, outn: *size) void = {
	if (*outn < len(altbuf)) {
		altbuf[*outn] = c;
		*outn += 1;
	};
};

// Replaces the old text in the current line with the new. The result is
// built in the alt buffer and copied back, since the line is being read and
// written at the same time.
fn do_sub(old: []u8, new: []u8, glob: bool) void = {
	let cur = 0z;
	let outn = 0z;
	for (true) {
		let ms = 0z;
		let me = 0z;
		if (!match_old(workbuf[cur..wlen], old, &ms, &me)) {
			for (let i = cur; i < wlen; i += 1) {
				put_alt(workbuf[i], &outn);
			};
			break;
		};
		for (let i = cur; i < cur + ms; i += 1) {
			put_alt(workbuf[i], &outn);
		};
		for (let j = 0z; j < len(new); j += 1) {
			if (new[j] == (1: u8)) {
				put_alt(('&': u8), &outn);
			} else if (new[j] == ('&': u8)) {
				for (let i = cur + ms; i < cur + me; i += 1) {
					put_alt(workbuf[i], &outn);
				};
			} else {
				put_alt(new[j], &outn);
			};
		};
		cur += me;
		if (me == 0) {
			// An empty match would otherwise spin in place forever.
			if (cur >= wlen) {
				break;
			};
			put_alt(workbuf[cur], &outn);
			cur += 1;
		};
		if (!glob) {
			for (let i = cur; i < wlen; i += 1) {
				put_alt(workbuf[i], &outn);
			};
			break;
		};
	};
	for (let i = 0z; i < outn; i += 1) {
		workbuf[i] = altbuf[i];
	};
	wlen = outn;
};

// Finds the old text in the line. A ".*" splits it into literal parts that
// must turn up in order; the last part is matched as late as possible so
// that a leading ".*" behaves greedily.
fn match_old(line: []u8, old: []u8, ms: *size, me: *size) bool = {
	let pos = 0z;
	let mstart = ~0z;
	let segstart = 0z;
	for (true) {
		let dot = len(old);
		let last = true;
		for (let i = segstart; i + 1 < len(old); i += 1) {
			if (old[i] == ('.': u8) && old[i + 1] == ('*': u8)) {
				dot = i;
				last = false;
				break;
			};
		};
		const seg = old[segstart..dot];
		if (len(seg) != 0) {
			if (mstart == ~0z) {
				const f = find_sub(line, seg, pos);
				if (f == ~0z) {
					return false;
				};
				mstart = f;
				pos = f + len(seg);
			} else if (last) {
				const f = find_last(line, seg, pos);
				if (f == ~0z) {
					return false;
				};
				pos = f + len(seg);
			} else {
				const f = find_sub(line, seg, pos);
				if (f == ~0z) {
					return false;
				};
				pos = f + len(seg);
			};
		} else {
			if (mstart == ~0z) {
				mstart = pos;
			};
			if (last) {
				pos = len(line);
			};
		};
		if (last) {
			break;
		};
		segstart = dot + 2;
	};
	if (mstart == ~0z) {
		mstart = 0;
	};
	*ms = mstart;
	*me = pos;
	return true;
};

fn find_sub(hay: []u8, needle: []u8, from: size) size = {
	if (len(needle) == 0) {
		return from;
	};
	if (len(needle) > len(hay) || from > len(hay) - len(needle)) {
		return ~0z;
	};
	for (let i = from; i + len(needle) <= len(hay); i += 1) {
		let ok = true;
		for (let j = 0z; j < len(needle); j += 1) {
			if (hay[i + j] != needle[j]) {
				ok = false;
				break;
			};
		};
		if (ok) {
			return i;
		};
	};
	return ~0z;
};

fn find_last(hay: []u8, needle: []u8, from: size) size = {
	if (len(needle) == 0) {
		return from;
	};
	if (len(needle) > len(hay) || from > len(hay)) {
		return ~0z;
	};
	let i = len(hay) - len(needle);
	for (true) {
		let ok = true;
		for (let j = 0z; j < len(needle); j += 1) {
			if (hay[i + j] != needle[j]) {
				ok = false;
				break;
			};
		};
		if (ok) {
			return i;
		};
		if (i <= from) {
			return ~0z;
		};
		i -= 1;
	};
};
