use lib;
use rt;
use tls;

def HEADSZ: size = 8192;
def HOPS: int = 5;
def TIMEOUT: u64 = 15000;

export type conn = struct {
	sock: i64,
	secure: bool,
	status: u64,
	sized: bool,
	chunked: bool,
	over: bool,
	left: u64,
	url: [MAXURL]u8,
	nurl: size,
	head: [HEADSZ]u8,
	nhead: size,
	buf: [4096]u8,
	pos: size,
	end: size,
	error: str,
};

fn fail(c: *conn, why: str) bool = {
	c.error = why;
	c.over = true;
	return false;
};

fn raw_recv(c: *conn, dest: []u8) i64 = {
	if (c.secure) {
		const n = tls::recv(dest);
		if (n < 0) {
			fail(c, tls::error());
		};
		return n;
	};
	let ip = 0u32;
	let port = 0u16;
	for (true) {
		const n = rt::sock_recvfrom(c.sock, dest, &ip, &port);
		if (n >= 0) {
			return n;
		};
		if (n != rt::SOCK_AGAIN) {
			fail(c, "the connection was lost");
			return -1;
		};
		if (!lib::wait_readable(c.sock, TIMEOUT)) {
			fail(c, "the server stopped answering");
			return -1;
		};
	};
};

fn raw_send(c: *conn, data: []u8) bool = {
	if (c.secure) {
		return tls::send(data) || fail(c, tls::error());
	};
	const end = rt::millis() + TIMEOUT;
	let at = 0z;
	for (at < len(data)) {
		const n = rt::sock_sendto(c.sock, data[at..], 0, 0);
		if (n > 0) {
			at += n: size;
			continue;
		};
		if (n != rt::SOCK_AGAIN || rt::millis() >= end) {
			return fail(c, "the connection was lost");
		};
		_ = rt::sleep_ms(5);
	};
	return true;
};

fn next(c: *conn) (u8 | void) = {
	if (c.pos == c.end) {
		const n = raw_recv(c, c.buf[..]);
		if (n <= 0) {
			if (n == 0) {
				fail(c, "the reply was cut short");
			};
			return;
		};
		c.pos = 0;
		c.end = n: size;
	};
	c.pos += 1;
	return c.buf[c.pos - 1];
};

export fn header(c: *conn, name: str) ([]u8 | void) = {
	let at = find(c.head[..c.nhead], "\n") + 1;
	for (at < c.nhead) {
		const rest = c.head[at..c.nhead];
		const n = find(rest, "\n");
		const line = rest[..n];
		const colon = find(line, ":");
		if (colon == len(bytes(name)) && colon < n && starts(line, name)) {
			return trim(line[colon + 1..]);
		};
		at += n + 1;
	};
};

fn read_head(c: *conn) bool = {
	c.nhead = 0;
	let width = 0z;
	for (true) {
		const b = match (next(c)) {
		case let b: u8 =>
			yield b;
		case void =>
			return false;
		};
		if (c.nhead == len(c.head)) {
			return fail(c, "the reply headers are too long");
		};
		c.head[c.nhead] = b;
		c.nhead += 1;
		if (b == '\n') {
			if (width == 0) {
				break;
			};
			width = 0;
		} else if (b != '\r') {
			width += 1;
		};
	};
	const h = c.head[..c.nhead];
	if (len(h) < 12 || !starts(h, "http/1.") || h[8] != ' '
			|| lib::number(h[9..12], &c.status) != 3) {
		return fail(c, "the reply is not HTTP");
	};
	return true;
};

fn body_kind(c: *conn) bool = {
	match (header(c, "transfer-encoding")) {
	case let v: []u8 =>
		if (!starts(v, "chunked") || len(v) != 7) {
			return fail(c, "unknown transfer encoding");
		};
		c.chunked = true;
	case void =>
		match (header(c, "content-length")) {
		case let v: []u8 =>
			if (len(v) > 18 || lib::number(v, &c.left) != len(v)
					|| len(v) == 0) {
				return fail(c, "bad content length");
			};
			c.sized = true;
			c.over = c.left == 0;
		case void => void;
		};
	};
	if (c.status == 204 || c.status == 304) {
		c.over = true;
	};
	return true;
};

fn request(c: *conn, u: *parts) bool = {
	let b: [MAXURL + 512]u8 = [0...];
	let s = sink { out = b, ... };
	add_all(&s, bytes("GET "));
	add_all(&s, u.path);
	add_all(&s, bytes(" HTTP/1.1\r\nHost: "));
	add_all(&s, u.authority);
	add_all(&s, bytes("\r\nUser-Agent: www/1.0\r\nAccept: */*\r\n"));
	add_all(&s, bytes("Accept-Encoding: identity\r\nConnection: close\r\n\r\n"));
	return raw_send(c, b[..s.n]);
};

fn fetch(c: *conn) bool = {
	let u = parts { ... };
	if (!split(c.url[..c.nurl], &u)) {
		return fail(c, "bad address");
	};
	const ip = lib::resolve(u.host);
	if (!ip.1) {
		return fail(c, "cannot find that host");
	};
	c.sock = rt::socket_new(1);
	if (c.sock < 0) {
		return fail(c, "no socket");
	};
	if (!rt::sock_connect(c.sock, ip.0, u.port)
			|| !lib::wait_writable(c.sock, TIMEOUT)) {
		return fail(c, "cannot connect");
	};
	if (u.secure && !tls::start(c.sock, u.host)) {
		return fail(c, tls::error());
	};
	c.secure = u.secure;
	if (!request(c, &u)) {
		return false;
	};
	for (true) {
		if (!read_head(c)) {
			return false;
		};
		if (c.status >= 200) {
			return body_kind(c);
		};
	};
};

fn moved(status: u64) bool = status == 301 || status == 302 || status == 303
	|| status == 307 || status == 308;

export fn close(c: *conn) void = {
	if (c.sock >= 0) {
		_ = rt::sock_close(c.sock);
		c.sock = -1;
	};
};

fn reset(c: *conn) void = {
	c.sock = -1;
	c.secure = false;
	c.status = 0;
	c.sized = false;
	c.chunked = false;
	c.over = false;
	c.left = 0;
	c.nhead = 0;
	c.pos = 0;
	c.end = 0;
	c.error = "";
};

export fn open(c: *conn, url: []u8) bool = {
	reset(c);
	c.nurl = join(url, [], c.url[..]);
	if (c.nurl == 0) {
		return fail(c, "bad address");
	};
	for (let hop = 0; hop <= HOPS; hop += 1) {
		if (!fetch(c)) {
			close(c);
			return false;
		};
		const to = match (header(c, "location")) {
		case let v: []u8 =>
			yield v;
		case void =>
			return true;
		};
		if (!moved(c.status)) {
			return true;
		};
		let dest: [MAXURL]u8 = [0...];
		const n = join(c.url[..c.nurl], to, dest[..]);
		const secure = c.secure;
		close(c);
		reset(c);
		if (n == 0) {
			return fail(c, "the page moved to a bad address");
		};
		if (secure && !starts(dest[..n], "https://")) {
			return fail(c, "refused to leave HTTPS for plain HTTP");
		};
		c.url[..n] = dest[..n];
		c.nurl = n;
	};
	return fail(c, "too many redirects");
};

fn hex(b: u8) (u8 | void) = {
	const l = lower(b);
	if (l >= '0' && l <= '9') {
		return l - '0';
	};
	if (l >= 'a' && l <= 'f') {
		return l - 'a' + 10;
	};
};

fn chunk_line(c: *conn, line: []u8) (size | void) = {
	let n = 0z;
	for (true) {
		const b = match (next(c)) {
		case let b: u8 =>
			yield b;
		case void =>
			return;
		};
		if (b == '\n') {
			break;
		};
		if (b == '\r') {
			continue;
		};
		if (n == len(line)) {
			fail(c, "bad chunked reply");
			return;
		};
		line[n] = b;
		n += 1;
	};
	return n;
};

fn chunk_next(c: *conn) bool = {
	let line: [256]u8 = [0...];
	const n = match (chunk_line(c, line[..])) {
	case let n: size =>
		yield n;
	case void =>
		return false;
	};
	let digits = 0z;
	for (digits < n) {
		match (hex(line[digits])) {
		case let d: u8 =>
			c.left = c.left * 16 + d;
		case void =>
			break;
		};
		digits += 1;
	};
	if (digits == 0 || digits > 15) {
		return fail(c, "bad chunked reply");
	};
	if (c.left > 0) {
		return true;
	};
	for (true) {
		match (chunk_line(c, line[..])) {
		case let n: size =>
			if (n == 0) {
				c.over = true;
				return true;
			};
		case void =>
			return false;
		};
	};
};

export fn read(c: *conn, dest: []u8) i64 = {
	if (len(c.error) > 0) {
		return -1;
	};
	if (c.over || len(dest) == 0) {
		return 0;
	};
	if (c.chunked && c.left == 0) {
		if (!chunk_next(c)) {
			return -1;
		};
		if (c.over) {
			return 0;
		};
	};
	const framed = c.chunked || c.sized;
	let n = len(dest);
	if (framed && n: u64 > c.left) {
		n = c.left: size;
	};
	let got = 0i64;
	if (c.pos < c.end) {
		if (n > c.end - c.pos) {
			n = c.end - c.pos;
		};
		dest[..n] = c.buf[c.pos..c.pos + n];
		c.pos += n;
		got = n: i64;
	} else {
		got = raw_recv(c, dest[..n]);
	};
	if (got < 0) {
		return -1;
	};
	if (got == 0) {
		if (framed) {
			fail(c, "the reply was cut short");
			return -1;
		};
		c.over = true;
		return 0;
	};
	if (framed) {
		c.left -= got: u64;
	};
	if (c.sized && c.left == 0) {
		c.over = true;
	};
	if (c.chunked && c.left == 0) {
		let end: [1]u8 = [0];
		match (chunk_line(c, end[..])) {
		case let n: size =>
			if (n != 0) {
				fail(c, "bad chunked reply");
				return -1;
			};
		case void =>
			return -1;
		};
	};
	return got;
};

export fn fill(c: *conn, dest: []u8) i64 = {
	let n = 0z;
	for (n < len(dest)) {
		const got = read(c, dest[n..]);
		if (got < 0) {
			return -1;
		};
		if (got == 0) {
			break;
		};
		n += got: size;
	};
	return n: i64;
};
