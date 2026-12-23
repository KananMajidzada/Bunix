use http;
use lib;
use rt;


let c: http::conn = http::conn { sock = -1, ... };
let buf: [16384]u8 = [0...];

fn text(b: []u8) str = *(&b: *str);

fn fetch_failed(url: []u8) never = {
	rt::print("httpget: cannot fetch ");
	rt::print(text(url));
	rt::print(": ");
	rt::println(c.error);
	rt::exit_with(1);
};

fn save_failed(file: str) never = {
	rt::print("httpget: cannot write ");
	rt::println(file);
	rt::exit_with(1);
};

fn save(file: str, url: []u8) void = {
	if (c.status != 200) {
		rt::print("httpget: the server answered ");
		rt::printnum(c.status);
		rt::println("");
		rt::exit_with(1);
	};
	if (rt::exists(file) && !rt::remove(file) || !rt::create(file)) {
		save_failed(file);
	};
	for (true) {
		const n = http::fill(&c, buf[..]);
		if (n == 0) {
			return;
		};
		if (n < 0) {
			_ = rt::remove(file);
			fetch_failed(url);
		};
		if (rt::appendto(file, buf[..n: size]) != n: size) {
			_ = rt::remove(file);
			save_failed(file);
		};
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	const saving = n == 3 && text(words[0]) == "-o";
	let line: [http::MAXURL]u8 = [0...];
	let nurl = 0z;
	if (n == 1 || saving) {
		nurl = http::typed(words[n - 1], line[..]);
	};
	if (nurl == 0) {
		rt::println("usage: httpget [-o file] <url>");
		rt::exit_with(1);
	};
	const url = line[..nurl];
	if (!http::open(&c, url)) {
		fetch_failed(url);
	};
	if (saving) {
		save(text(words[1]), url);
		return;
	};
	rt::write(c.head[..c.nhead]);
	for (true) {
		const got = http::read(&c, buf[..]);
		if (got < 0) {
			fetch_failed(url);
		};
		if (got == 0) {
			break;
		};
		rt::write(buf[..got: size]);
	};
};
