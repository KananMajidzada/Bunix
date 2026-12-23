use lib;
use rt;

def DISCOVER: u8 = 1;
def OFFER: u8 = 2;
def REQUEST: u8 = 3;
def ACK: u8 = 5;
def NAK: u8 = 6;
def BROADCAST: u32 = 0xFFFFFFFF;

type lease = struct {
	kind: u8,
	addr: u32,
	server: u32,
	mask: u32,
	gw: u32,
	dns: u32,
	secs: u32,
	renew: u32,
	rebind: u32,
};

let mac: [6]u8 = [0...];
let sock: i64 = -1;

fn get32(p: []u8, off: size) u32 = {
	return ((p[off]: u32) << 24) | ((p[off + 1]: u32) << 16)
		| ((p[off + 2]: u32) << 8) | (p[off + 3]: u32);
};

fn put32(p: []u8, off: size, v: u32) void = {
	p[off] = (v >> 24): u8;
	p[off + 1] = (v >> 16): u8;
	p[off + 2] = (v >> 8): u8;
	p[off + 3] = v: u8;
};

fn option32(p: []u8, at: *size, code: u8, v: u32) void = {
	p[*at] = code;
	p[*at + 1] = 4;
	put32(p, *at + 2, v);
	*at += 6;
};

fn send(xid: u32, kind: u8, l: *lease, to: u32) bool = {
	let p: [300]u8 = [0...];
	const bound = to != BROADCAST || l.kind == ACK;
	p[0] = 1;
	p[1] = 1;
	p[2] = 6;
	put32(p, 4, xid);
	if (bound) {
		put32(p, 12, l.addr);
	} else {
		p[10] = 0x80;
	};
	p[28..34] = mac[..];
	put32(p, 236, 0x63825363);
	p[240] = 53;
	p[241] = 1;
	p[242] = kind;
	let at = 243z;
	if (kind == REQUEST && !bound) {
		option32(p, &at, 50, l.addr);
		option32(p, &at, 54, l.server);
	};
	p[at] = 55;
	p[at + 1] = 6;
	const want: [6]u8 = [1, 3, 6, 51, 58, 59];
	p[at + 2..at + 8] = want[..];
	p[at + 8] = 255;
	return rt::sock_sendto(sock, p[..], to, 67) > 0;
};

fn parse(p: []u8, xid: u32, l: *lease) bool = {
	if (len(p) < 241 || p[0] != 2 || get32(p, 4) != xid
			|| !lib::str_eq(p[28..34], mac[..])
			|| get32(p, 236) != 0x63825363) {
		return false;
	};
	*l = lease { addr = get32(p, 16), secs = 3600, ... };
	let o = 240z;
	for (o < len(p) && p[o] != 255) {
		if (p[o] == 0) {
			o += 1;
			continue;
		};
		if (o + 1 >= len(p) || p[o + 1]: size > len(p) - o - 2) {
			break;
		};
		const n = p[o + 1]: size;
		if (p[o] == 53 && n == 1) {
			l.kind = p[o + 2];
		};
		if (n >= 4) {
			const v = get32(p, o + 2);
			switch (p[o]) {
			case 1 =>
				l.mask = v;
			case 3 =>
				l.gw = v;
			case 6 =>
				l.dns = v;
			case 51 =>
				l.secs = v;
			case 54 =>
				l.server = v;
			case 58 =>
				l.renew = v;
			case 59 =>
				l.rebind = v;
			case => void;
			};
		};
		o += 2 + n;
	};
	return l.kind != 0;
};

fn receive(xid: u32, want: u8, l: *lease) bool = {
	const end = rt::millis() + 3000;
	for (rt::millis() < end && lib::wait_readable(sock, end - rt::millis())) {
		let p: [1472]u8 = [0...];
		let ip = 0u32;
		let port = 0u16;
		const n = rt::sock_recvfrom(sock, p[..], &ip, &port);
		let r = lease { ... };
		if (n <= 0 || port != 67 || !parse(p[..n: size], xid, &r)) {
			continue;
		};
		if (r.kind == NAK && want == ACK) {
			l.kind = NAK;
			return false;
		};
		if (r.kind == want && r.addr != 0) {
			*l = r;
			return true;
		};
	};
	return false;
};

fn acquire(l: *lease) bool = {
	for (let try = 0; try < 4; try += 1) {
		const xid = lib::random32();
		*l = lease { ... };
		rt::println("dhcp: sending discover");
		if (!send(xid, DISCOVER, l, BROADCAST)) {
			rt::println("dhcp: send failed");
			return false;
		};
		if (!receive(xid, OFFER, l)) {
			continue;
		};
		rt::print("dhcp: offer ");
		lib::print_ip(l.addr);
		rt::println("");
		const server = l.server;
		if (send(xid, REQUEST, l, BROADCAST) && receive(xid, ACK, l)) {
			l.server = if (l.server == 0) server else l.server;
			return true;
		};
	};
	return false;
};

fn renew(l: *lease, to: u32) bool = {
	const xid = lib::random32();
	let r = *l;
	if (!send(xid, REQUEST, l, to) || !receive(xid, ACK, &r)) {
		l.kind = r.kind;
		return false;
	};
	r.server = if (r.server == 0) l.server else r.server;
	*l = r;
	return true;
};

fn apply(l: *lease) bool = {
	l.mask = if (l.mask == 0) 0xFFFFFF00 else l.mask;
	l.dns = if (l.dns == 0) l.gw else l.dns;
	let cfg: [64]u8 = [0...];
	let at = 0z;
	const fields = [l.addr, l.mask, l.gw, l.dns];
	for (let i = 0z; i < len(fields); i += 1) {
		at += lib::fmt_ip(fields[i], cfg[at..]);
		cfg[at] = if (i < 3) ' ' else '\n';
		at += 1;
	};
	if (rt::writefile("/dev/netcfg", cfg[..at]) != at) {
		rt::println("dhcp: cannot set the address");
		return false;
	};
	return true;
};

fn report(what: str, l: *lease) void = {
	rt::print(what);
	lib::print_ip(l.addr);
	rt::print(" mask ");
	lib::print_ip(l.mask);
	rt::print(" gw ");
	lib::print_ip(l.gw);
	rt::print(" dns ");
	lib::print_ip(l.dns);
	rt::print(" lease ");
	rt::printnum(l.secs);
	rt::println("s");
};

fn pause(ms: u64) void = {
	if (rt::sleep_ms(ms) != 0 && rt::sigpending() != 0) {
		rt::exit_with(1);
	};
};

fn hold(l: *lease) void = {
	const start = rt::millis();
	const t1 = (if (l.renew != 0) l.renew else l.secs / 2): u64 * 1000;
	const t2 = (if (l.rebind != 0) l.rebind
		else l.secs / 8 * 7): u64 * 1000;
	const end = l.secs: u64 * 1000;
	pause(t1);
	for (rt::millis() - start < end && l.kind != NAK) {
		const late = rt::millis() - start >= t2;
		if (renew(l, if (late) BROADCAST else l.server)) {
			if (apply(l)) {
				report("dhcp: renewed ", l);
			};
			return;
		};
		pause(end / 16 + 1);
	};
	rt::println(if (l.kind == NAK) "dhcp: lease refused"
		else "dhcp: lease expired");
	for (!acquire(l) || !apply(l)) {
		pause(10000);
	};
	report("dhcp: got ", l);
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const stay = a == "-d";
	if (len(a) != 0 && !stay) {
		rt::println("usage: dhcp [-d]");
		rt::exit_with(1);
	};
	sock = rt::socket_new(2);
	if (sock < 0 || !rt::sock_bind(sock, 0, 68) || !lib::our_mac(mac[..])) {
		rt::println("dhcp: no socket (is a NIC present?)");
		rt::exit_with(1);
	};
	let l = lease { ... };
	if (!acquire(&l)) {
		rt::println("dhcp: no answer from a server");
		rt::exit_with(1);
	};
	if (!apply(&l)) {
		rt::exit_with(1);
	};
	report("dhcp: got ", &l);
	for (stay) {
		hold(&l);
	};
};
