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
	for (let i = 0z; i < 4; i += 1) {
		fields[i] = 0;
	};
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
	for (let i = 0z; i < len(out) && i < 6; i += 1) {
		out[i] = 0;
	};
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
			*pos += 2;
			return *pos <= len(resp);
		};
		*pos += l + 1;
	};
	return false;
};

// Parses a DNS answer for an A record. Returns the address (zero when
// none), whether one was found, and whether the TC bit was set.
fn dns_parse(resp: []u8, q0: u8, q1: u8) (u32, bool, bool) = {
	if (len(resp) < 12 || resp[0] != q0 || resp[1] != q1) {
		return (0, false, false);
	};
	let pos = 12z;
	let qd = ((resp[4]: size) << 8) | (resp[5]: size);
	for (let qi = 0z; qi < qd; qi += 1) {
		if (!dns_skip_name(resp, &pos)) {
			return (0, false, false);
		};
		pos += 4;
	};
	let an = ((resp[6]: size) << 8) | (resp[7]: size);
	for (let ai = 0z; ai < an && pos + 12 <= len(resp); ai += 1) {
		if (!dns_skip_name(resp, &pos)) {
			break;
		};
		if (pos + 10 > len(resp)) {
			break;
		};
		const typ = ((resp[pos]: u32) << 8) | (resp[pos + 1]: u32);
		const rdlen = ((resp[pos + 8]: size) << 8)
			| (resp[pos + 9]: size);
		pos += 10;
		if (typ == 1 && rdlen == 4 && pos + 4 <= len(resp)) {
			const r = ((resp[pos]: u32) << 24)
				| ((resp[pos + 1]: u32) << 16)
				| ((resp[pos + 2]: u32) << 8)
				| (resp[pos + 3]: u32);
			return (r, true, (resp[2] & 0x02) != 0);
		};
		pos += rdlen;
	};
	return (0, false, (resp[2] & 0x02) != 0);
};

// DNS over TCP: two-byte length prefix, then the message.
fn resolve_tcp(q: []u8) (u32, bool) = {
	const s = rt::socket_new(1);
	if (s < 0) {
		return (0, false);
	};
	let out: (u32, bool) = (0, false);
	defer rt::sock_close(s);
	if (!rt::sock_connect(s, dns_addr(), 53)) {
		return out;
	};
	if (!wait_writable(s, 5000)) {
		return out;
	};
	let hdr: [2]u8 = [0...];
	hdr[0] = (len(q) >> 8): u8;
	hdr[1] = len(q): u8;
	let sent = 0z;
	for (sent < len(hdr)) {
		const n = rt::sock_sendto(s, hdr[sent..], dns_addr(), 53);
		if (n <= 0) {
			return out;
		};
		sent += n: size;
	};
	sent = 0;
	for (sent < len(q)) {
		const n = rt::sock_sendto(s, q[sent..], dns_addr(), 53);
		if (n <= 0) {
			return out;
		};
		sent += n: size;
	};
	let resp: [4096]u8 = [0...];
	for (let i = 0z; i < len(resp); i += 1) {
		resp[i] = 0;
	};
	let have = 0z;
	let want = 0z;
	let deadline = rt::millis() + 5000;
	for (rt::millis() < deadline && (want == 0 || have < want + 2)) {
		let saddr = 0u32;
		let sport = 0u16;
		const n = rt::sock_recvfrom(s, resp[have..], &saddr, &sport);
		if (n < 0) {
			if (!wait_readable(s, 500)) {
				break;
			};
			continue;
		};
		if (n == 0) {
			break;
		};
		have += n: size;
		if (want == 0 && have >= 2) {
			want = (((resp[0]: size) << 8) | (resp[1]: size));
			if (want == 0 || want + 2 > len(resp)) {
				return out;
			};
		};
	};
	if (want == 0 || have < want + 2) {
		return out;
	};
	const msg = resp[2..2 + want];
	const r = dns_parse(msg, q[0], q[1]);
	return (r.0, r.1);
};

// Resolves a name to an IPv4 address: dotted quad first, then DNS A.
export fn resolve(name: []u8) (u32, bool) = {
	const num = parse_ip(name);
	if (num.1) {
		return num;
	};
	if (len(name) == 0 || len(name) > 200) {
		return (0, false);
	};
	let q: [256]u8 = [0...];
	// Do not trust the initializer on reused stack pages: the header
	// fields we never write (flags, counts) must start at zero.
	for (let i = 0z; i < len(q); i += 1) {
		q[i] = 0;
	};
	q[2] = 0x01;
	q[5] = 1;
	q[11] = 1;
	let o = 12z;
	let at = 0z;
	for (at < len(name)) {
		let lab = 0z;
		for (at + lab < len(name) && name[at + lab] != ('.': u8)) {
			lab += 1;
		};
		if (lab == 0 || o + lab + 1 >= len(q)) {
			return (0, false);
		};
		q[o] = lab: u8;
		o += 1;
		for (let i = 0z; i < lab; i += 1) {
			q[o + i] = name[at + i];
		};
		o += lab;
		at += lab + 1;
	};
	q[o] = 0;
	o += 1;
	q[o + 1] = 1;
	q[o + 3] = 1;
	o += 4;
	// EDNS OPT: accept a 1232-byte answer over UDP instead of a 512-byte
	// truncation. The TTL and RDLEN bytes stay zero.
	q[o] = 0;
	o += 1;
	q[o + 1] = 41;
	o += 2;
	q[o] = 4;
	q[o + 1] = 0xD0;
	o += 2;
	o += 6;
	const s = rt::socket_new(2);
	if (s < 0) {
		return (0, false);
	};
	let ok = false;
	let truncated = false;
	let result = 0u32;
	// Up to three tries, each with a fresh transaction id: a lost query
	// or answer must not fail the whole lookup.
	for (let attempt = 0; attempt < 3 && !ok && !truncated; attempt += 1) {
		const qid = ((rt::millis() ^ 0x51F3 ^ (attempt: u64) * 0x9E37)
			& 0xFFFF): u16;
		q[0] = (qid >> 8): u8;
		q[1] = (qid & 0xFF): u8;
		if (rt::sock_sendto(s, q[..o], dns_addr(), 53) < 0) {
			continue;
		};
		let resp: [1500]u8 = [0...];
		let deadline = rt::millis() + 1500;
		for (rt::millis() < deadline && !ok) {
			if (rt::sock_poll(s, false)) {
				let sip = 0u32;
				let sport = 0u16;
				const n = rt::sock_recvfrom(s, resp[..], &sip, &sport);
				if (n < 12) {
					continue;
				};
				const m = n: size;
				const r = dns_parse(resp[..m], q[0], q[1]);
				if (r.2) {
					truncated = true;
				};
				if (r.1) {
					result = r.0;
					ok = true;
				};
			} else {
				_ = rt::sleep_ms(10);
			};
		};
	};
	_ = rt::sock_close(s);
	if (truncated && !ok) {
		return resolve_tcp(q[..o]);
	};
	return (result, ok);
};

// Fetches http://host:port/path with HTTP/1.0 into dest, headers included.
// Returns the byte count, zero when the connection failed.
export fn http_get(host: []u8, port: u64, path: []u8, dest: []u8) size = {
	const r = resolve(host);
	if (!r.1) {
		return 0;
	};
	const s = rt::socket_new(1);
	if (s < 0) {
		return 0;
	};
	if (!rt::sock_connect(s, r.0, port)) {
		_ = rt::sock_close(s);
		return 0;
	};
	if (!wait_writable(s, 10000)) {
		_ = rt::sock_close(s);
		return 0;
	};
	let req: [640]u8 = [0...];
	let o = 0z;
	const pre = "GET ";
	const pb = *(&pre: *[]u8);
	for (let i = 0z; i < len(pb); i += 1) {
		req[o] = pb[i];
		o += 1;
	};
	if (len(path) == 0) {
		req[o] = ('/': u8);
		o += 1;
	} else {
		for (let i = 0z; i < len(path) && o < len(req); i += 1) {
			req[o] = path[i];
			o += 1;
		};
	};
	const mid = " HTTP/1.0\r\nHost: ";
	const mb = *(&mid: *[]u8);
	for (let i = 0z; i < len(mb); i += 1) {
		req[o] = mb[i];
		o += 1;
	};
	for (let i = 0z; i < len(host) && o < len(req); i += 1) {
		req[o] = host[i];
		o += 1;
	};
	const post = "\r\n\r\n";
	const ob = *(&post: *[]u8);
	for (let i = 0z; i < len(ob); i += 1) {
		req[o] = ob[i];
		o += 1;
	};
	let sent = 0z;
	for (sent < o) {
		const n = rt::sock_sendto(s, req[sent..o], r.0, port);
		if (n <= 0) {
			break;
		};
		sent += n: size;
	};
	let sip = 0u32;
	let sport = 0u16;
	let total = 0z;
	let idle = 0;
	for (total < len(dest) && idle < 3) {
		const n = rt::sock_recvfrom(s, dest[total..], &sip, &sport);
		if (n == 0) {
			break;
		};
		if (n < 0) {
			if (wait_readable(s, 5000)) {
				idle = 0;
			} else {
				idle += 1;
			};
			continue;
		};
		idle = 0;
		total += n: size;
	};
	_ = rt::sock_close(s);
	return total;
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
		_ = rt::sleep_ms(5);
	};
	return rt::sock_poll(s, true);
};
