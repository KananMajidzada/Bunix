// IPv4 input, ICMP echo, port unreachable.

// Returns total length to use: header total, clamped to the buffer.
fn ip_tot(p: []u8, ihl: size) size = {
	let tot = rd16(p, 2): size;
	if (tot < ihl || tot > len(p)) {
		tot = len(p);
	};
	return tot;
};

fn ip_dispatch(src: u32, proto: u8, p: []u8, ihl: size, tot: size) void = {
	const payload = p[ihl..tot];
	const dst = rd32(p, 16);
	if (proto == 1) {
		icmp_input(src, payload);
	} else if (proto == 6) {
		tcp_input(src, dst, payload);
	} else if (proto == 17) {
		udp_input(src, p[..tot], ihl);
	};
};

// One reassembling datagram at a time, 4096 bytes at most, dropped after
// 15 idle seconds. Fragmented DNS answers and the like survive; a second
// fragmented datagram simply replaces the first.
let re_used = false;
let re_src = 0u32;
let re_dst = 0u32;
let re_id = 0u16;
let re_proto = 0u8;
let re_end: size = 0;
let re_got: size = 0;
let re_time: u64 = 0;
let re_hdr: [20]u8 = [0...];
let re_buf: [4096]u8 = [0...];
let re_have: [4096]u8 = [0...];
let re_pkt: [4116]u8 = [0...];

fn ip_fragment(p: []u8, ihl: size, tot: size, proto: u8, src: u32,
		off: size, more: bool) void = {
	if (ihl != 20) {
		return;
	};
	const plen = tot - ihl;
	const end = off + plen;
	if (end > 4096) {
		return;
	};
	const now = now_ms();
	if (re_used && now - re_time > 15000) {
		re_used = false;
	};
	if (!re_used || re_src != src || re_dst != rd32(p, 16)
			|| re_id != rd16(p, 4) || re_proto != proto) {
		re_used = true;
		re_src = src;
		re_dst = rd32(p, 16);
		re_id = rd16(p, 4);
		re_proto = proto;
		re_end = 0;
		re_got = 0;
		for (let i = 0z; i < 4096; i += 1) {
			re_have[i] = 0;
		};
	};
	if (off == 0) {
		for (let i = 0z; i < 20; i += 1) {
			re_hdr[i] = p[i];
		};
	};
	for (let i = 0z; i < plen; i += 1) {
		const at = off + i;
		if (re_have[at] == 0) {
			re_have[at] = 1;
			re_got += 1;
		};
		re_buf[at] = p[ihl + i];
	};
	if (!more && re_end == 0) {
		re_end = end;
	};
	re_time = now;
	if (re_end > 0 && re_got >= re_end) {
		for (let i = 0z; i < 20; i += 1) {
			re_pkt[i] = re_hdr[i];
		};
		const total = 20 + re_end;
		wr16(re_pkt[..], 2, total: u16);
		wr16(re_pkt[..], 6, 0);
		wr16(re_pkt[..], 10, 0);
		for (let i = 0z; i < re_end; i += 1) {
			re_pkt[20 + i] = re_buf[i];
		};
		re_used = false;
		ip_dispatch(re_src, re_proto, re_pkt[..total], 20, total);
	};
};

export fn ip_input(p: []u8) void = {
	if (len(p) < 20 || (p[0] >> 4) != 4) {
		return;
	};
	const ihl = ((p[0] & 0xF): size) * 4;
	if (ihl < 20 || len(p) < ihl) {
		return;
	};
	const tot = ip_tot(p, ihl);
	const proto = p[9];
	const src = rd32(p, 12);
	const dst = rd32(p, 16);
	const on_us = dst == myip || dst == 0xFFFFFFFF || dst == 0
		|| dst == (myip | ~mymask) || dst == 0x7F000001;
	if (!on_us) {
		// A DHCP reply may be unicast to the offered address before we
		// own it; the client socket bound to port 68 will judge it.
		let dhcp = false;
		if (proto == 17 && tot >= ihl + 4) {
			dhcp = rd16(p, ihl + 2) == 68;
		};
		if (!dhcp) {
			return;
		};
	};
	const frag = rd16(p, 6);
	const mf = (frag & 0x2000) != 0;
	const foff = ((frag & 0x1FFF): size) * 8;
	if (mf || foff != 0) {
		ip_fragment(p, ihl, tot, proto, src, foff, mf);
		return;
	};
	ip_dispatch(src, proto, p, ihl, tot);
};

fn icmp_send(type_: u8, code: u8, dst: u32, quote: []u8, rest: []u8) void = {
	const seg = seg_scratch();
	for (let i = 0z; i < len(seg); i += 1) {
		seg[i] = 0;
	};
	seg[0] = type_;
	seg[1] = code;
	for (let i = 0z; i < len(rest) && 4 + i < len(seg); i += 1) {
		seg[4 + i] = rest[i];
	};
	let n = 8z;
	for (let i = 0z; i < len(quote) && n + i < len(seg); i += 1) {
		seg[n + i] = quote[i];
		n += 1;
	};
	wr16(seg[..], 2, csum_done(csum(seg[..n], 0)));
	_ = ip_send(dst, 1, seg[..n]);
};

export fn icmp_unreach(dst: u32, orig_ip: []u8) void = {
	// type 3, code 3 (port unreachable), quote the IP header + 8 bytes
	let q: [28]u8 = [0...];
	for (let i = 0z; i < len(orig_ip) && i < 28; i += 1) {
		q[i] = orig_ip[i];
	};
	const rest: [4]u8 = [0...];
	icmp_send(3, 3, dst, q[..], rest[..]);
};

fn icmp_input(src: u32, p: []u8) void = {
	if (len(p) < 8) {
		return;
	};
	if (p[0] == 8 && p[1] == 0) {
		// echo request: answer with the same body, type 0
		const seg = seg_scratch();
		for (let i = 0z; i < len(p) && i < len(seg); i += 1) {
			seg[i] = p[i];
		};
		seg[0] = 0;
		wr16(seg[..], 2, 0);
		wr16(seg[..], 2, csum_done(csum(seg[..len(p)], 0)));
		_ = ip_send(src, 1, seg[..len(p)]);
	} else if (p[0] == 0 && p[1] == 0) {
		raw_deliver(src, p);
	};
};
