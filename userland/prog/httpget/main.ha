use lib;
use rt;

// Fetches a URL over HTTP/1.0 and prints the full reply (headers included).
// Usage: httpget http://host[:port][/path]
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let url: []u8 = words[0][0..0];
	for (let i = 0z; i < n; i += 1) {
		if (words[i][0] != ('-': u8)) {
			url = words[i];
		};
	};
	if (len(url) == 0) {
		rt::println("usage: httpget <url>");
		rt::exit_with(1);
	};
	// Strip an http:// prefix.
	const pfx = "http://";
	const pb = *(&pfx: *[]u8);
	if (lib::has_prefix(url, pb)) {
		url = url[len(pb)..];
	};
	let host: []u8 = url[0..0];
	let path: []u8 = url[0..0];
	let port: u64 = 80;
	let slash = len(url);
	for (let i = 0z; i < len(url); i += 1) {
		if (url[i] == ('/': u8)) {
			slash = i;
			break;
		};
	};
	path = url[slash..];
	const authority = url[..slash];
	let colon = len(authority);
	for (let i = 0z; i < len(authority); i += 1) {
		if (authority[i] == (':': u8)) {
			colon = i;
			break;
		};
	};
	host = authority[..colon];
	if (colon < len(authority)) {
		let v: u64 = 0;
		if (lib::number(authority[colon + 1..], &v) != 0) {
			port = v;
		};
	};
	if (len(host) == 0) {
		rt::println("httpget: bad url");
		rt::exit_with(1);
	};
	let win = rt::page_alloc(16);
	if (win == 0) {
		rt::println("httpget: out of memory");
		rt::exit_with(1);
	};
	const buf = (win: *[65536]u8)[..];
	const total = lib::http_get(host, port, path, buf[..]);
	if (total == 0) {
		rt::print("httpget: cannot fetch ");
		rt::println(*(&host: *str));
		rt::exit_with(1);
	};
	rt::write(buf[..total]);
};
