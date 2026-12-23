// IPv4 input, ICMP echo, port unreachable.

fn ip_for_us(dst: u32) bool = {
	return dst == myip || dst == 0xFFFFFFFF || dst == 0
		|| ip_broadcast(dst);
};

export fn ip_input(p: []u8) void = {
	if (len(p) < 20 || (p[0] >> 4) != 4) {
		return;
	};
	const ihl = ((p[0] & 0xF): size) * 4;
	if (ihl < 20 || ihl > len(p)) {
		return;
	};
	if (csum(p[..ihl], 0) != 0xFFFF) {
		return;
	};
	const tot = rd16(p, 2): size;
	if (tot < ihl || tot > len(p) || tot > 1500) {
		return;
	};
	// fragmented packets are dropped, not reassembled
	if ((rd16(p, 6) & 0x3FFF) != 0) {
		return;
	};
	const proto = p[9];
	const src = rd32(p, 12);
	const dst = rd32(p, 16);
	if (!ip_for_us(dst)) {
		return;
	};
	const payload = p[ihl..tot];
	if (proto == 1) {
		icmp_input(src, dst, payload);
	} else if (proto == 6) {
		tcp_input(src, dst, payload);
	} else if (proto == 17) {
		udp_input(src, dst, p[..tot], ihl);
	};
};

fn icmp_send(src: u32, type_: u8, code: u8, dst: u32, quote: []u8,
		rest: []u8) void = {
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
	for (let i = 0z; i < len(quote) && n < len(seg); i += 1) {
		seg[n] = quote[i];
		n += 1;
	};
	wr16(seg[..], 2, csum_done(csum(seg[..n], 0)));
	_ = ip_send_from(src, dst, 1, seg[..n]);
};

export fn icmp_unreach(origin: u32, our_ip: u32, orig_ip: []u8) void = {
	if (origin == 0 || origin == 0xFFFFFFFF || (origin >> 28) == 0xE) {
		return;
	};
	if (our_ip == 0 || ip_broadcast(our_ip) || (our_ip >> 28) == 0xE) {
		return;
	};
	// type 3, code 3 (port unreachable), quote the IP header + 8 bytes
	let q: [28]u8 = [0...];
	for (let i = 0z; i < len(orig_ip) && i < 28; i += 1) {
		q[i] = orig_ip[i];
	};
	const rest: [4]u8 = [0...];
	icmp_send(our_ip, 3, 3, origin, q[..], rest[..]);
};

fn icmp_input(src: u32, dst: u32, p: []u8) void = {
	if (len(p) < 8 || csum(p, 0) != 0xFFFF) {
		return;
	};
	if (p[0] == 8 && p[1] == 0) {
		if (dst == 0 || ip_broadcast(dst) || (dst >> 28) == 0xE) {
			return;
		};
		// echo request: answer with the same body, type 0
		const seg = seg_scratch();
		for (let i = 0z; i < len(p) && i < len(seg); i += 1) {
			seg[i] = p[i];
		};
		seg[0] = 0;
		wr16(seg[..], 2, 0);
		wr16(seg[..], 2, csum_done(csum(seg[..len(p)], 0)));
		_ = ip_send_from(dst, src, 1, seg[..len(p)]);
	} else if (p[0] == 0 && p[1] == 0) {
		raw_deliver(src, p);
	};
};
