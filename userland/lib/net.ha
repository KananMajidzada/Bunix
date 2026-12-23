use rt;

// Shared helpers for the network tools.

// Parses a dotted quad starting at *at. On success *at sits just past it.
fn parse_ip_at(data: []u8, at: *size) (u32, bool) = {
	let ip = 0u32;
	for (let part = 0; part < 4; part += 1) {
		let v = 0u32;
		let digits = 0;
		for (*at < len(data) && data[*at] >= ('0': u8)
				&& data[*at] <= ('9': u8)) {
			v = v * 10 + ((data[*at] - ('0': u8)): u32);
			*at += 1;
			digits += 1;
			if (v > 255) {
				return (0, false);
			};
		};
		if (digits == 0 || v > 255) {
			return (0, false);
		};
		ip = (ip << 8) | v;
		if (part < 3) {
			if (*at >= len(data) || data[*at] != ('.': u8)) {
				return (0, false);
			};
			*at += 1;
		};
	};
	return (ip, true);
};

// Parses "a.b.c.d" into a host-order u32 (a in the top byte).
export fn parse_ip(b: []u8) (u32, bool) = {
	let at = 0z;
	const r = parse_ip_at(b, &at);
	if (!r.1 || at != len(b)) {
		return (0, false);
	};
	return r;
};

// Writes "a.b.c.d" into buf, returns the length.
export fn fmt_ip(ip: u32, buf: []u8) size = {
	let n = 0z;
	for (let part = 0u32; part < 4; part += 1) {
		if (part != 0 && n < len(buf)) {
			buf[n] = ('.': u8);
			n += 1;
		};
		let v = ((ip >> (24u32 - 8u32 * part)) & 0xFF): u64;
		let tmp: [4]u8 = [0...];
		let tn = 0z;
		if (v == 0) {
			tmp[0] = ('0': u8);
			tn = 1;
		};
		for (v != 0) {
			tmp[tn] = ('0': u8) + ((v % 10): u8);
			tn += 1;
			v /= 10;
		};
		for (let i = 0z; i < tn && n < len(buf); i += 1) {
			buf[n] = tmp[tn - 1 - i];
			n += 1;
		};
	};
	return n;
};

export fn print_ip(ip: u32) void = {
	let buf: [16]u8 = [0...];
	const n = fmt_ip(ip, buf[..]);
	rt::write(buf[..n]);
};

// The four fields of /dev/netcfg: ip, mask, gw, dns. Missing stay zero.
export fn cfg_fields(fields: *[4]u32) bool = {
	let buf: [96]u8 = [0...];
	const n = rt::readfile("/dev/netcfg", buf[..]);
	if (n == 0) {
		return false;
	};
	let at = 0z;
	let got = 0z;
	for (got < 4) {
		for (at < n && (buf[at] == (' ': u8) || buf[at] == ('\t': u8)
				|| buf[at] == ('\n': u8) || buf[at] == ('\r': u8))) {
			at += 1;
		};
		if (at >= n) {
			break;
		};
		const r = parse_ip_at(buf[..n], &at);
		if (!r.1) {
			break;
		};
		fields[got] = r.0;
		got += 1;
	};
	return got > 0;
};

// The DNS server: fourth field of /dev/netcfg, else the gateway, else
// the QEMU slirp address.
export fn dns_addr() u32 = {
	let fields: [4]u32 = [0...];
	if (cfg_fields(&fields)) {
		if (fields[3] != 0) {
			return fields[3];
		};
		if (fields[2] != 0) {
			return fields[2];
		};
	};
	return 0x0A000203;
};

// Our MAC address from /dev/netinfo ("mac xx:xx:...").
export fn our_mac(out: []u8) bool = {
	let buf: [512]u8 = [0...];
	const n = rt::netinfo(buf[..]);
	if (n == 0 || len(out) < 6) {
		return false;
	};
	let at = 0z;
	for (at + 4 <= n && !(buf[at] == ('m': u8) && buf[at + 1] == ('a': u8)
			&& buf[at + 2] == ('c': u8) && buf[at + 3] == (' ': u8))) {
		at += 1;
	};
	if (at + 4 > n) {
		return false;
	};
	at += 4;
	for (let i = 0z; i < 6; i += 1) {
		if (at + 2 > n) {
			return false;
		};
		let v = 0u8;
		for (let k = 0z; k < 2; k += 1) {
			const c = buf[at + k];
			v = (v << 4): u8;
			if (c >= ('0': u8) && c <= ('9': u8)) {
				v |= c - ('0': u8);
			} else if (c >= ('a': u8) && c <= ('f': u8)) {
				v |= c - ('a': u8) + 10;
			} else if (c >= ('A': u8) && c <= ('F': u8)) {
				v |= c - ('A': u8) + 10;
			} else {
				return false;
			};
		};
		out[i] = v;
		at += 2;
		if (i < 5) {
			at += 1;
		};
	};
	return true;
};

// One's complement checksum over data. For ICMP.
export fn net_csum(data: []u8) u16 = {
	let s = 0u32;
	let i = 0z;
	for (i + 2 <= len(data)) {
		s += ((data[i]: u32) << 8) | (data[i + 1]: u32);
		i += 2;
	};
	if (i < len(data)) {
		s += (data[i]: u32) << 8;
	};
	for ((s >> 16) != 0) {
		s = (s & 0xFFFF) + (s >> 16);
	};
	return (~s): u16;
};

fn dns_skip_name(resp: []u8, pos: *size) bool = {
	for (*pos < len(resp)) {
		const l = resp[*pos]: size;
		if (l == 0) {
			*pos += 1;
			return true;
		};
		if ((l & 0xC0) == 0xC0) {
			if (*pos + 2 > len(resp)) {
				return false;
			};
			*pos += 2;
			return true;
		};
		if (l > 63 || *pos + l + 1 > len(resp)) {
			return false;
		};
		*pos += l + 1;
	};
	return false;
};

def DNS_TRIES: u64 = 3;

export fn random32() u32 = {
	let b: [4]u8 = [0...];
	if (!rt::getrandom(b[..], 4)) {
		return (rt::millis(): u32 * 0x9E3779B1) ^ rt::mypid(): u32;
	};
	return *(&b: *u32);
};

fn dns_question(name: []u8, q: []u8) size = {
	const id = random32();
	q[0] = (id >> 8): u8;
	q[1] = id: u8;
	q[2] = 1;
	q[5] = 1;
	let o = 12z;
	let start = 0z;
	for (let i = 0z; i <= len(name); i += 1) {
		if (i < len(name) && name[i] != '.') {
			continue;
		};
		const lab = name[start..i];
		if (len(lab) == 0 && i == len(name) && start > 0) {
			break;
		};
		if (len(lab) == 0 || len(lab) > 63 || o + len(lab) + 6 > len(q)) {
			return 0;
		};
		q[o] = len(lab): u8;
		for (let k = 0z; k < len(lab); k += 1) {
			q[o + 1 + k] = lab[k];
		};
		o += len(lab) + 1;
		start = i + 1;
	};
	q[o + 2] = 1;
	q[o + 4] = 1;
	return o + 5;
};

fn be16(b: []u8, at: size) u32 = ((b[at]: u32) << 8) | (b[at + 1]: u32);

fn dns_answer(q: []u8, r: []u8) (u32 | bool | void) = {
	if (len(r) < len(q) || r[0] != q[0] || r[1] != q[1]
			|| (r[2] & 0x80) == 0 || be16(r, 4) != 1
			|| !str_eq(r[12..len(q)], q[12..])) {
		return;
	};
	if ((r[3] & 0x0F) != 0) {
		return false;
	};
	let pos = len(q);
	for (let left = be16(r, 6); left > 0; left -= 1) {
		if (!dns_skip_name(r, &pos) || pos + 10 > len(r)) {
			return false;
		};
		const kind = be16(r, pos);
		const class = be16(r, pos + 2);
		const n = be16(r, pos + 8): size;
		pos += 10;
		if (n > len(r) - pos) {
			return false;
		};
		if (kind == 1 && class == 1 && n == 4) {
			return (be16(r, pos) << 16) | be16(r, pos + 2);
		};
		pos += n;
	};
	return false;
};

export fn resolve(name: []u8) (u32, bool) = {
	const num = parse_ip(name);
	if (num.1) {
		return num;
	};
	let q: [272]u8 = [0...];
	const n = dns_question(name, q[..]);
	const s = rt::socket_new(2);
	if (n == 0 || s < 0) {
		_ = rt::sock_close(s);
		return (0, false);
	};
	defer rt::sock_close(s);
	const dns = dns_addr();
	for (let try = 0u64; try < DNS_TRIES; try += 1) {
		if (rt::sock_sendto(s, q[..n], dns, 53) < 0) {
			return (0, false);
		};
		const end = rt::millis() + 1000 * (try + 1);
		for (rt::millis() < end && wait_readable(s, end - rt::millis())) {
			let r: [1472]u8 = [0...];
			let ip = 0u32;
			let port = 0u16;
			const got = rt::sock_recvfrom(s, r[..], &ip, &port);
			if (got < 12 || ip != dns || port != 53) {
				continue;
			};
			match (dns_answer(q[..n], r[..got: size])) {
			case let a: u32 =>
				return (a, true);
			case bool =>
				return (0, false);
			case void => void;
			};
		};
	};
	return (0, false);
};

// Waits until the socket is readable, or the deadline passes.
export fn wait_readable(s: i64, timeout_ms: u64) bool = {
	let end = rt::millis() + timeout_ms;
	for (rt::millis() < end) {
		if (rt::sock_poll(s, false)) {
			return true;
		};
		_ = rt::sleep_ms(5);
	};
	return rt::sock_poll(s, false);
};

// Waits until the socket is writable (TCP established), or the deadline.
export fn wait_writable(s: i64, timeout_ms: u64) bool = {
	let end = rt::millis() + timeout_ms;
	for (rt::millis() < end) {
		if (rt::sock_poll(s, true)) {
			return true;
		};
		if (rt::sock_poll(s, false)) {
			return false;
		};
		_ = rt::sleep_ms(5);
	};
	return rt::sock_poll(s, true);
};
