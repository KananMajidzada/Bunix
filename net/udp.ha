// UDP datagrams and raw ICMP delivery to sockets.

export fn udp_input(src: u32, orig_ip: []u8, ihl: size) void = {
	const p = orig_ip[ihl..];
	if (len(p) < 8) {
		return;
	};
	const sport = rd16(p, 0);
	const dport = rd16(p, 2);
	let ulen = rd16(p, 4): size;
	if (ulen < 8 || ulen > len(p)) {
		ulen = len(p);
	};
	const payload = p[8..ulen];
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (!s.used || s.kind != SK_DGRAM || !s.bound || s.lport != dport) {
			continue;
		};
		if (s.connected && (s.rip != src || s.rport != sport)) {
			continue;
		};
		if (s.dq_count >= 4) {
			return;
		};
		const slot = ((s.dq_head + s.dq_count) % 4): size;
		let n = len(payload);
		if (n > DGRAMSZ - 4) {
			n = DGRAMSZ - 4;
		};
		sdata_put(s, 8192 + slot * DGRAMSZ, payload[..n]);
		s.dlen[slot] = n: u16;
		s.dsip[slot] = src;
		s.dsport[slot] = sport;
		s.dq_count += 1;
		return;
	};
	icmp_unreach(src, orig_ip);
};

export fn pseudo_csum(src: u32, dst: u32, proto: u8, len_: size, seg: []u8) u16 = {
	let ph: [12]u8 = [0...];
	wr32(ph[..], 0, src);
	wr32(ph[..], 4, dst);
	ph[8] = 0;
	ph[9] = proto;
	wr16(ph[..], 10, len_: u16);
	let s = csum(ph[..], 0);
	s = csum(seg, s);
	return csum_done(s);
};

export fn udp_send(s: *sock, dst: u32, dport: u16, data: []u8) i64 = {
	if (dport == 0) {
		return -1;
	};
	_ = sock_ephemeral(s);
	let n = len(data);
	if (n > 1400) {
		n = 1400;
	};
	const seg = seg_scratch();
	wr16(seg[..], 0, s.lport);
	wr16(seg[..], 2, dport);
	wr16(seg[..], 4, (8 + n): u16);
	wr16(seg[..], 6, 0);
	for (let i = 0z; i < n; i += 1) {
		seg[8 + i] = data[i];
	};
	let c = pseudo_csum(myip, dst, 17, 8 + n, seg[..8 + n]);
	if (c == 0) {
		c = 0xFFFF;
	};
	wr16(seg[..], 6, c);
	if (!ip_send(dst, 17, seg[..8 + n])) {
		return -1;
	};
	return n: i64;
};

export fn raw_deliver(src: u32, p: []u8) void = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (!s.used || s.kind != SK_RAWICMP || s.dq_count >= 4) {
			continue;
		};
		if (s.connected && s.rip != src) {
			continue;
		};
		const slot = ((s.dq_head + s.dq_count) % 4): size;
		let n = len(p);
		if (n > DGRAMSZ - 4) {
			n = DGRAMSZ - 4;
		};
		sdata_put(s, 8192 + slot * DGRAMSZ, p[..n]);
		s.dlen[slot] = n: u16;
		s.dsip[slot] = src;
		s.dsport[slot] = 0;
		s.dq_count += 1;
		return;
	};
};

export fn raw_send(s: *sock, dst: u32, data: []u8) i64 = {
	let d = dst;
	if (d == 0) {
		d = s.rip;
	};
	if (d == 0) {
		return -1;
	};
	if (!ip_send(d, 1, data)) {
		return -1;
	};
	return len(data): i64;
};
