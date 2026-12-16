use lib;
use rt;

// Asks a DHCP server for an address and sets it with /dev/netcfg.
fn ip_at(p: []u8, off: size) u32 = {
	return ((p[off]: u32) << 24) | ((p[off + 1]: u32) << 16)
		| ((p[off + 2]: u32) << 8) | (p[off + 3]: u32);
};

fn put_ip(buf: []u8, at: *size, ip: u32) void = {
	const n = lib::fmt_ip(ip, buf[*at..]);
	*at += n;
};

// Returns the DHCP message type (53 option), 0 when there is none.
fn scan_opts(p: []u8, server: *u32, mask: *u32, gw: *u32, dns: *u32) u8 = {
	let msg: u8 = 0;
	let o = 240z;
	for (o + 1 < len(p)) {
		const code = p[o];
		if (code == 255) {
			break;
		};
		if (code == 0) {
			o += 1;
			continue;
		};
		const l = p[o + 1]: size;
		if (o + 2 + l > len(p)) {
			break;
		};
		if (code == 53 && l >= 1) {
			msg = p[o + 2];
		} else if (code == 54 && l >= 4) {
			*server = ip_at(p, o + 2);
		} else if (code == 1 && l >= 4) {
			*mask = ip_at(p, o + 2);
		} else if (code == 3 && l >= 4) {
			*gw = ip_at(p, o + 2);
		} else if (code == 6 && l >= 4) {
			*dns = ip_at(p, o + 2);
		};
		o += 2 + l;
	};
	return msg;
};

fn build(pkt: []u8, xid: u32, mac: []u8, mtype: u8, want: u32, server: u32) void = {
	for (let i = 0z; i < len(pkt); i += 1) {
		pkt[i] = 0;
	};
	pkt[0] = 1;
	pkt[1] = 1;
	pkt[2] = 6;
	pkt[4] = (xid >> 24): u8;
	pkt[5] = (xid >> 16): u8;
	pkt[6] = (xid >> 8): u8;
	pkt[7] = xid: u8;
	pkt[10] = 0x80;
	for (let i = 0z; i < 6 && i < len(mac); i += 1) {
		pkt[28 + i] = mac[i];
	};
	pkt[236] = 99;
	pkt[237] = 130;
	pkt[238] = 83;
	pkt[239] = 99;
	let o = 240z;
	pkt[o] = 53;
	pkt[o + 1] = 1;
	pkt[o + 2] = mtype;
	o += 3;
	if (want != 0) {
		pkt[o] = 50;
		pkt[o + 1] = 4;
		pkt[o + 2] = (want >> 24): u8;
		pkt[o + 3] = (want >> 16): u8;
		pkt[o + 4] = (want >> 8): u8;
		pkt[o + 5] = want: u8;
		o += 6;
	};
	if (server != 0 && mtype == 3) {
		pkt[o] = 54;
		pkt[o + 1] = 4;
		pkt[o + 2] = (server >> 24): u8;
		pkt[o + 3] = (server >> 16): u8;
		pkt[o + 4] = (server >> 8): u8;
		pkt[o + 5] = server: u8;
		o += 6;
	};
	pkt[o] = 61;
	pkt[o + 1] = 7;
	pkt[o + 2] = 1;
	for (let i = 0z; i < 6 && i < len(mac); i += 1) {
		pkt[o + 3 + i] = mac[i];
	};
	o += 9;
	pkt[o] = 12;
	pkt[o + 1] = 5;
	pkt[o + 2] = ('b': u8);
	pkt[o + 3] = ('u': u8);
	pkt[o + 4] = ('n': u8);
	pkt[o + 5] = ('i': u8);
	pkt[o + 6] = ('x': u8);
	o += 7;
	pkt[o] = 55;
	pkt[o + 1] = 3;
	pkt[o + 2] = 1;
	pkt[o + 3] = 3;
	pkt[o + 4] = 6;
	o += 5;
	pkt[o] = 255;
};

export @symbol("main") fn main() void = {
	let mac: [6]u8 = [0...];
	_ = lib::our_mac(mac[..]);
	const s = rt::socket_new(2);
	if (s < 0 || !rt::sock_bind(s, 0, 68)) {
		rt::println("dhcp: no socket (is a NIC present?)");
		rt::exit_with(1);
	};
	const xid_base = ((rt::millis() ^ (rt::mypid() << 16)): u32) | 1;
	let pkt: [300]u8 = [0...];
	let offered = 0u32;
	let server = 0u32;
	let mask = 0u32;
	let gw = 0u32;
	let dns = 0u32;
	let finished = false;
	for (let attempt = 0; attempt < 3 && !finished; attempt += 1) {
		const xid = xid_base + (attempt: u32);
		build(pkt[..], xid, mac[..], 1, 0, 0);
		rt::println("dhcp: sending discover");
		if (rt::sock_sendto(s, pkt[..], 0xFFFFFFFF, 67) < 0) {
			rt::println("dhcp: send failed");
			rt::exit_with(1);
		};
		if (!lib::wait_readable(s, 5000)) {
			continue;
		};
		let resp: [512]u8 = [0...];
		let sip = 0u32;
		let sport = 0u16;
		const n = rt::sock_recvfrom(s, resp[..], &sip, &sport);
		if (n < 240) {
			continue;
		};
		const m = n: size;
		if (resp[0] != 2) {
			continue;
		};
		const rx = ip_at(resp[..], 4);
		if (rx != xid) {
			continue;
		};
		const yi = ip_at(resp[..], 16);
		if (yi == 0) {
			continue;
		};
		let srv = 0u32;
		let mk = 0u32;
		let g = 0u32;
		let dn = 0u32;
		if (scan_opts(resp[..m], &srv, &mk, &g, &dn) != 2) {
			continue;
		};
		offered = yi;
		server = srv;
		mask = mk;
		gw = g;
		dns = dn;
		rt::print("dhcp: offer ");
		lib::print_ip(yi);
		rt::println("");
		// Request the offered address, then wait for the ACK. A fresh
		// offer while waiting means: request that one instead.
		build(pkt[..], xid, mac[..], 3, offered, server);
		if (rt::sock_sendto(s, pkt[..], 0xFFFFFFFF, 67) < 0) {
			continue;
		};
		let acked = false;
		let resends = 0;
		let deadline = rt::millis() + 5000;
		for (rt::millis() < deadline && !acked) {
			if (!lib::wait_readable(s, 500)) {
				continue;
			};
			const n2 = rt::sock_recvfrom(s, resp[..], &sip, &sport);
			if (n2 < 240) {
				continue;
			};
			const m2 = n2: size;
			if (ip_at(resp[..], 4) != xid) {
				continue;
			};
			let srv2 = 0u32;
			let mk2 = 0u32;
			let g2 = 0u32;
			let dn2 = 0u32;
			const mt = scan_opts(resp[..m2], &srv2, &mk2, &g2, &dn2);
			if (mt == 5) {
				if (mk2 != 0) {
					mask = mk2;
				};
				if (g2 != 0) {
					gw = g2;
				};
				if (dn2 != 0) {
					dns = dn2;
				};
				acked = true;
			} else if (mt == 2 && resends < 3) {
				const yi2 = ip_at(resp[..], 16);
				if (yi2 != 0) {
					offered = yi2;
					server = srv2;
				};
				resends += 1;
				build(pkt[..], xid, mac[..], 3, offered, server);
				_ = rt::sock_sendto(s, pkt[..], 0xFFFFFFFF, 67);
			};
		};
		if (acked) {
			finished = true;
		};
	};
	_ = rt::sock_close(s);
	if (!finished) {
		rt::println("dhcp: no answer from a server");
		rt::exit_with(1);
	};
	if (mask == 0) {
		mask = 0xFFFFFF00;
	};
	let cfg: [64]u8 = [0...];
	let at = 0z;
	put_ip(cfg[..], &at, offered);
	cfg[at] = (' ': u8);
	at += 1;
	put_ip(cfg[..], &at, mask);
	cfg[at] = (' ': u8);
	at += 1;
	put_ip(cfg[..], &at, gw);
	cfg[at] = (' ': u8);
	at += 1;
	put_ip(cfg[..], &at, dns);
	cfg[at] = ('\n': u8);
	at += 1;
	_ = rt::writefile("/dev/netcfg", cfg[..at]);
	rt::print("dhcp: got ");
	lib::print_ip(offered);
	rt::print(" mask ");
	lib::print_ip(mask);
	rt::print(" gw ");
	lib::print_ip(gw);
	rt::print(" dns ");
	lib::print_ip(dns);
	rt::println("");
};
