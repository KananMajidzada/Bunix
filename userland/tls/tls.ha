use lib;
use rt;

def BUNDLE: str = "/usr/lib/cacert.pem";
def EXTRA: str = "/mnt/etc/ca.pem";
def ARENA: size = 131072;
def TIMEOUT: u64 = 15000;

type rdfn = fn(ctx: uintptr, buf: *[*]u8, n: size) int;
type wrfn = fn(ctx: uintptr, buf: *[*]u8, n: size) int;

@symbol("tls_store_size") fn c_store_size() size;
@symbol("tls_size") fn c_size() size;
@symbol("tls_store_init") fn c_store_init(s: uintptr, arena: uintptr, cap: size) void;
@symbol("tls_store_feed") fn c_store_feed(s: uintptr, p: *[*]u8, n: size) size;
@symbol("tls_start") fn c_start(t: uintptr, s: uintptr, host: *[*]u8, days: u32,
	secs: u32, seed: *[*]u8, seedlen: size, rd: *rdfn, wr: *wrfn,
	ctx: uintptr) int;
@symbol("tls_read") fn c_read(t: uintptr, buf: *[*]u8, n: size) int;
@symbol("tls_write") fn c_write(t: uintptr, buf: *[*]u8, n: size) int;
@symbol("tls_error") fn c_error(t: uintptr) int;

@symbol("tls_hash_init") fn c_hash_init(h: *hash) void;
@symbol("tls_hash_add") fn c_hash_add(h: *hash, p: *[*]u8, n: size) void;
@symbol("tls_hash_sum") fn c_hash_sum(h: *hash, out: *[32]u8) void;

export type hash = [16]u64;

let store: uintptr = 0;
let session: uintptr = 0;
let sock: i64 = -1;
let nca: size = 0;
let why: str = "";

fn pages(n: size) u64 = ((n + 4095) / 4096): u64;

fn load(path: str) void = {
	let b: [4096]u8 = [0...];
	let off = 0u64;
	for (true) {
		const n = rt::readat(path, off, b[..]);
		if (n == 0) {
			break;
		};
		nca = c_store_feed(store, &b: *[*]u8, n);
		off += n: u64;
	};
};

fn setup() bool = {
	if (session != 0) {
		return nca > 0;
	};
	const arena = rt::page_alloc(pages(ARENA));
	const s = rt::page_alloc(pages(c_store_size()));
	const t = rt::page_alloc(pages(c_size()));
	if (arena == 0 || s == 0 || t == 0) {
		why = "out of memory";
		return false;
	};
	store = s;
	session = t;
	c_store_init(store, arena, ARENA);
	load(BUNDLE);
	load(EXTRA);
	if (nca == 0) {
		why = "no certificate authorities are installed";
	};
	return nca > 0;
};

fn field(b: []u8, at: size, n: size, v: *u32) bool = {
	let x: u64 = 0;
	if (at + n > len(b) || lib::number(b[at..at + n], &x) != n) {
		return false;
	};
	*v = x: u32;
	return true;
};

fn now(days: *u32, secs: *u32) bool = {
	let b: [32]u8 = [0...];
	const n = rt::readfile("/proc/date", b[..]);
	let y = 0u32;
	let m = 0u32;
	let d = 0u32;
	let hour = 0u32;
	let min = 0u32;
	let sec = 0u32;
	if (!field(b[..n], 0, 4, &y) || !field(b[..n], 5, 2, &m)
			|| !field(b[..n], 8, 2, &d)
			|| !field(b[..n], 11, 2, &hour)
			|| !field(b[..n], 14, 2, &min)
			|| !field(b[..n], 17, 2, &sec)) {
		return false;
	};
	if (y < 2025 || m < 1 || m > 12 || d < 1 || d > 31 || hour > 23
			|| min > 59 || sec > 59) {
		return false;
	};
	const yy = if (m <= 2) y - 1 else y;
	const mm = if (m <= 2) m + 9 else m - 3;
	*days = yy * 365 + yy / 4 - yy / 100 + yy / 400
		+ (153 * mm + 2) / 5 + d - 1 + 60;
	*secs = hour * 3600 + min * 60 + sec;
	return true;
};

fn pull(ctx: uintptr, buf: *[*]u8, n: size) int = {
	let ip = 0u32;
	let port = 0u16;
	for (true) {
		const got = rt::sock_recvfrom(sock, buf[..n], &ip, &port);
		if (got > 0) {
			return got: int;
		};
		if (got != rt::SOCK_AGAIN || !lib::wait_readable(sock, TIMEOUT)) {
			return -1;
		};
	};
};

fn push(ctx: uintptr, buf: *[*]u8, n: size) int = {
	const end = rt::millis() + TIMEOUT;
	for (rt::millis() < end) {
		const sent = rt::sock_sendto(sock, buf[..n], 0, 0);
		if (sent > 0) {
			return sent: int;
		};
		if (sent != rt::SOCK_AGAIN) {
			break;
		};
		_ = rt::sleep_ms(5);
	};
	return -1;
};

fn explain(e: int) str = {
	switch (e) {
	case 8 =>
		return "no secure random numbers";
	case 31 =>
		return "the connection was lost";
	case 54 =>
		return "the certificate has expired or is not valid yet";
	case 56 =>
		return "the certificate is for another host";
	case 62 =>
		return "the certificate is not from a known authority";
	case =>
		if (e > 32 && e < 64) {
			return "the certificate is not valid";
		};
		if (e >= 256) {
			return "the server and this client share no secure settings";
		};
		return "the secure connection failed";
	};
};

export fn error() str = why;

export fn hash_new() hash = {
	let h: hash = [0...];
	c_hash_init(&h);
	return h;
};

export fn hash_add(h: *hash, b: []u8) void = {
	if (len(b) > 0) {
		c_hash_add(h, *(&b: **[*]u8), len(b));
	};
};

export fn hash_sum(h: *hash) [32]u8 = {
	let sum: [32]u8 = [0...];
	c_hash_sum(h, &sum);
	return sum;
};

export fn start(s: i64, host: []u8) bool = {
	let name: [256]u8 = [0...];
	let seed: [32]u8 = [0...];
	let days = 0u32;
	let secs = 0u32;
	if (len(host) == 0 || len(host) >= len(name)) {
		why = "bad host name";
		return false;
	};
	if (!rt::getrandom(seed[..], len(seed))) {
		why = "no secure random numbers (the CPU needs RDRAND)";
		return false;
	};
	if (!now(&days, &secs)) {
		why = "the clock is not set";
		return false;
	};
	if (!setup()) {
		return false;
	};
	for (let i = 0z; i < len(host); i += 1) {
		name[i] = host[i];
	};
	sock = s;
	const e = c_start(session, store, &name: *[*]u8, days, secs,
		&seed: *[*]u8, len(seed), &pull, &push, 0);
	if (e != 0) {
		why = explain(e);
		return false;
	};
	return true;
};

export fn send(data: []u8) bool = {
	if (len(data) > 0 && c_write(session, *(&data: **[*]u8), len(data)) != 0) {
		why = explain(c_error(session));
		return false;
	};
	return true;
};

export fn recv(dest: []u8) i64 = {
	if (len(dest) == 0) {
		return 0;
	};
	const n = c_read(session, *(&dest: **[*]u8), len(dest));
	if (n < 0) {
		why = explain(c_error(session));
	};
	return n: i64;
};
