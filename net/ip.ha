// IPv4 input, ICMP echo, port unreachable.

// Returns total length to use: header total, clamped to the buffer.
fn ip_tot(p: []u8, ihl: size) size = {
	let tot = rd16(p, 2): size;
	if (tot < ihl || tot > len(p)) {
		tot = len(p);
	};
	return tot;
};

export fn ip_input(p: []u8) void = {
	if (len(p) < 20 || (p[0] >> 4) != 4) {
		return;
	};
	const ihl = ((p[0] & 0xF): size) * 4;
	if (ihl < 20 || len(p) < ihl) {
		return;
	};
	// fragmented packets are dropped, not reassembled
	if ((rd16(p, 6) & 0x3FFF) != 0) {
		return;
	};
	const tot = ip_tot(p, ihl);
	const proto = p[9];
	const src = rd32(p, 12);
	const dst = rd32(p, 16);
	if (dst != myip && dst != 0xFFFFFFFF && dst != 0) {
		return;
	};
	const payload = p[ihl..tot];
	if (proto == 1) {
		icmp_input(src, payload);
	} else if (proto == 6) {
		tcp_input(src, payload);
	} else if (proto == 17) {
		udp_input(src, p[..tot], ihl);
	};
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
