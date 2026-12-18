// TCP: active/passive open, data, FIN close, retransmit on poll timers.

def F_FIN: u8 = 0x01;
def F_SYN: u8 = 0x02;
def F_RST: u8 = 0x04;
def F_PSH: u8 = 0x08;
def F_ACK: u8 = 0x10;

let isn_seed: u32 = 0x1234;
let nopay: [1]u8 = [0];

fn seq_lt(a: u32, b: u32) bool = {
	return ((a - b): i32) < 0;
};

fn isn_next() u32 = {
	isn_seed += 0x9E37;
	return ((now_ms() & 0xFFFFFFFF): u32) ^ (isn_seed << 16 | isn_seed);
};

fn adv_wnd(s: *sock) u16 = {
	if (s.rlen >= 8192) {
		return 0;
	};
	return (8192 - s.rlen): u16;
};

fn tcp_out(s: *sock, seq: u32, flags: u8, payload: []u8, with_mss: bool) bool = {
	const seg = seg_scratch();
	let src = s.lip;
	if (src == 0) {
		src = myip;
	};
	if (s.rip == 0x7F000001) {
		src = 0x7F000001;
	};
	const hdrlen: size = if (with_mss) 24 else 20;
	wr16(seg[..], 0, s.lport);
	wr16(seg[..], 2, s.rport);
	wr32(seg[..], 4, seq);
	wr32(seg[..], 8, s.rcv_nxt);
	seg[12] = ((hdrlen / 4): u8) << 4;
	seg[13] = flags;
	wr16(seg[..], 14, adv_wnd(s));
	wr16(seg[..], 16, 0);
	wr16(seg[..], 18, 0);
	if (with_mss) {
		seg[20] = 2;
		seg[21] = 4;
		wr16(seg[..], 22, 1460);
	};
	for (let i = 0z; i < len(payload); i += 1) {
		seg[hdrlen + i] = payload[i];
	};
	wr16(seg[..], 16, pseudo_csum(src, s.rip, 6, hdrlen + len(payload),
		seg[..hdrlen + len(payload)]));
	return ip_send(s.rip, 6, seg[..hdrlen + len(payload)]);
};

fn tcp_rst(sport: u16, dstip: u32, dport: u16, seq: u32, ackv: u32) void = {
	const seg = seg_scratch();
	wr16(seg[..], 0, sport);
	wr16(seg[..], 2, dport);
	wr32(seg[..], 4, seq);
	wr32(seg[..], 8, ackv);
	seg[12] = 0x50;
	seg[13] = F_RST | F_ACK;
	wr16(seg[..], 14, 0);
	wr16(seg[..], 16, pseudo_csum(myip, dstip, 6, 20, seg[..20]));
	_ = ip_send(dstip, 6, seg[..20]);
};

fn find_tcp(sip: u32, sport: u16, dport: u16) i64 = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (s.used && s.kind == SK_STREAM && s.state != TS_LISTEN
				&& s.state != TS_CLOSED
				&& s.lport == dport && s.rip == sip && s.rport == sport) {
			return i: i64;
		};
	};
	return -1;
};

fn find_listener(dport: u16) i64 = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (s.used && s.kind == SK_STREAM && s.state == TS_LISTEN
				&& s.lport == dport) {
			return i: i64;
		};
	};
	return -1;
};

fn parse_mss(p: []u8, doff: size) u32 = {
	let i = 20z;
	for (i < doff) {
		const kind = p[i];
		if (kind == 0) {
			break;
		};
		if (kind == 1) {
			i += 1;
			continue;
		};
		if (i + 1 >= doff) {
			break;
		};
		const l = p[i + 1]: size;
		if (l < 2 || i + l > doff) {
			break;
		};
		if (kind == 2 && l >= 4) {
			return rd16(p, i + 2): u32;
		};
		i += l;
	};
	return 0;
};

// Drop acked bytes; true when a sent FIN got acked.
fn ack_process(s: *sock, ackv: u32) bool = {
	if (seq_lt(ackv, s.una) || seq_lt(s.nxt, ackv)) {
		return false;
	};
	let diff = ackv - s.una;
	if (diff == 0) {
		return false;
	};
	s.rto = 300;
	s.retries = 0;
	let sent = s.nxt - s.una;
	if (s.fin_sent) {
		sent -= 1;
	};
	let data_ack = diff;
	if (data_ack > sent) {
		data_ack = sent;
	};
	if (data_ack > 0) {
		s.shead += data_ack: size;
		s.slen -= data_ack: size;
		s.una += data_ack;
		if (s.shead >= 4096 && s.slen > 0) {
			for (let i = 0z; i < s.slen; i += 1) {
				sdata_set(s, i, sdata_byte(s, s.shead + i));
			};
			s.shead = 0;
		} else if (s.slen == 0) {
			s.shead = 0;
		};
	};
	if (s.fin_sent && ackv == s.nxt) {
		s.una = ackv;
		return true;
	};
	return false;
};

fn tcp_pump(s: *sock) void = {
	if (s.state != TS_ESTAB && s.state != TS_FINWAIT && s.state != TS_CLOSEWAIT) {
		return;
	};
	let tmp: [1460]u8 = [0...];
	for (let guard = 0; guard < 64; guard += 1) {
		if (s.slen == 0) {
			break;
		};
		let sent = s.nxt - s.una;
		if (s.fin_sent) {
			sent -= 1;
		};
		if (sent >= (s.slen: u32)) {
			break;
		};
		if (s.wnd <= sent) {
			break;
		};
		let seglen = s.mss;
		if (seglen > s.slen - (sent: size)) {
			seglen = (s.slen - (sent: size)): u32;
		};
		if (seglen > s.wnd - sent) {
			seglen = s.wnd - sent;
		};
		if (seglen == 0) {
			break;
		};
		sdata_get(s, s.shead + (sent: size), tmp[..seglen: size]);
		if (!tcp_out(s, s.nxt, F_ACK | F_PSH, tmp[..seglen: size], false)) {
			break;
		};
		s.nxt += seglen;
		s.rstamp = now_ms();
	};
	if (s.fin_pending && !s.fin_sent && s.slen == 0) {
		if (tcp_out(s, s.nxt, F_ACK | F_FIN, nopay[0..0], false)) {
			s.fin_sent = true;
			s.fin_pending = false;
			s.nxt += 1;
			s.rstamp = now_ms();
			if (s.state == TS_CLOSEWAIT) {
				s.state = TS_LASTACK;
			};
		};
	};
};

fn tcp_connect_sock(s: *sock, ip: u32, port: u16) bool = {
	if (s.state != TS_CLOSED || port == 0) {
		return false;
	};
	_ = sock_ephemeral(s);
	s.rip = ip;
	s.rport = port;
	s.connected = true;
	s.iss = isn_next();
	s.una = s.iss;
	s.nxt = s.iss + 1;
	s.rcv_nxt = 0;
	s.wnd = 8192;
	s.mss = 1460;
	s.rto = 300;
	s.retries = 0;
	s.rstamp = now_ms();
	s.state = TS_SYNSENT;
	_ = tcp_out(s, s.iss, F_SYN, nopay[0..0], true);
	return true;
};

export fn tcp_send(s: *sock, data: []u8) i64 = {
	if (s.state != TS_ESTAB && s.state != TS_CLOSEWAIT) {
		return -1;
	};
	if (s.shead > 0) {
		for (let i = 0z; i < s.slen; i += 1) {
			sdata_set(s, i, sdata_byte(s, s.shead + i));
		};
		s.shead = 0;
	};
	if (s.slen >= 8192) {
		return -1;
	};
	let n = len(data);
	if (n > 8192 - s.slen) {
		n = 8192 - s.slen;
	};
	sdata_put(s, s.slen, data[..n]);
	s.slen += n;
	tcp_pump(s);
	return n: i64;
};

// Appends bytes that are next in sequence to the receive ring.
fn tcp_append(s: *sock, p: []u8) void = {
	let room = 8192 - s.rlen;
	let take = len(p);
	if (take > room) {
		take = room;
	};
	const wpos = (s.rpos + s.rlen) % 8192;
	for (let k = 0z; k < take; k += 1) {
		sdata_set(s, 8192 + ((wpos + k) % 8192), p[k]);
	};
	s.rlen += take;
	s.rcv_nxt += take: u32;
};

// Moves the one stored out-of-order segment into the ring while it is
// the next thing expected. Its bytes live at offset 16384 of the socket
// page and shift down as they are consumed.
fn tcp_drain_ooo(s: *sock) void = {
	for (s.ooo_valid && s.ooo_seq == s.rcv_nxt && s.rlen < 8192) {
		let chunk: [512]u8 = [0...];
		let take = s.ooo_len;
		if (take > len(chunk)) {
			take = len(chunk);
		};
		const room = 8192 - s.rlen;
		if (take > room) {
			take = room;
		};
		sdata_get(s, 16384, chunk[..take]);
		for (let i = take; i < s.ooo_len; i += 1) {
			sdata_set(s, 16384 + (i - take), sdata_byte(s, 16384 + i));
		};
		s.ooo_len -= take;
		s.ooo_seq += take: u32;
		tcp_append(s, chunk[..take]);
		if (s.ooo_len == 0) {
			const was_fin = s.ooo_fin;
			s.ooo_valid = false;
			s.ooo_fin = false;
			if (was_fin) {
				s.rcv_nxt += 1;
				s.fin_rcvd = true;
				if (s.state == TS_ESTAB) {
					s.state = TS_CLOSEWAIT;
				};
			};
		};
	};
};

export fn tcp_recv(s: *sock, buf: []u8) i64 = {
	if (s.rlen > 0) {
		let n = s.rlen;
		if (n > len(buf)) {
			n = len(buf);
		};
		for (let i = 0z; i < n; i += 1) {
			buf[i] = sdata_byte(s, 8192 + ((s.rpos + i) % 8192));
		};
		s.rpos = (s.rpos + n) % 8192;
		s.rlen -= n;
		tcp_drain_ooo(s);
		// tell the peer we drained space
		if (s.state == TS_ESTAB || s.state == TS_CLOSEWAIT) {
			_ = tcp_out(s, s.nxt, F_ACK, nopay[0..0], false);
		};
		return n: i64;
	};
	if (s.fin_rcvd) {
		return 0;
	};
	return -1;
};

fn tcp_close_free(i: i32) void = {
	const s = &socks[i: size];
	for (let k = 0z; k < s.acc_count: size; k += 1) {
		const ci = s.accq[((s.acc_head + k): size) % 4];
		if (ci >= 0 && (ci: size) < MAXSOCK && socks[ci: size].used) {
			socks[ci: size].used = false;
		};
	};
	socks[i: size].used = false;
};

export fn sock_close(i: i32) bool = {
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return false;
	};
	const s = &socks[i: size];
	if (s.kind != SK_STREAM) {
		s.used = false;
		return true;
	};
	if (s.state == TS_LISTEN) {
		tcp_close_free(i);
		return true;
	};
	if (s.state == TS_ESTAB) {
		s.fin_pending = true;
		s.state = TS_FINWAIT;
		tcp_pump(s);
		return true;
	};
	if (s.state == TS_CLOSEWAIT) {
		s.fin_pending = true;
		tcp_pump(s);
		return true;
	};
	s.used = false;
	return true;
};

export fn sock_listen(i: i32, backlog: u32) bool = {
	_ = backlog;
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return false;
	};
	const s = &socks[i: size];
	if (s.kind != SK_STREAM || !s.bound) {
		return false;
	};
	s.state = TS_LISTEN;
	return true;
};

export fn sock_accept(i: i32) i32 = {
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return -1;
	};
	const s = &socks[i: size];
	if (s.state != TS_LISTEN || s.acc_count == 0) {
		return -1;
	};
	const ci = s.accq[s.acc_head];
	s.acc_head = (s.acc_head + 1) % 4;
	s.acc_count -= 1;
	if (ci < 0 || (ci: size) >= MAXSOCK || !socks[ci: size].used) {
		return -1;
	};
	return ci;
};

export fn sock_connect(i: i32, ip: u32, port: u16) bool = {
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return false;
	};
	const s = &socks[i: size];
	if (s.kind == SK_STREAM) {
		return tcp_connect_sock(s, ip, port);
	};
	if (s.kind == SK_DGRAM) {
		if (port == 0 && ip == 0) {
			s.connected = false;
			return true;
		};
		_ = sock_ephemeral(s);
		s.rip = ip;
		s.rport = port;
		s.connected = true;
		return true;
	};
	s.rip = ip;
	s.connected = true;
	return true;
};

export fn sock_shutdown(i: i32, how: i32) bool = {
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return false;
	};
	const s = &socks[i: size];
	if (s.kind != SK_STREAM) {
		return false;
	};
	if (how == 0) { // SHUT_RD: stop receiving
		s.rlen = 0;
		return true;
	};
	if (how == 1) { // SHUT_WR: stop sending
		s.fin_pending = true;
		tcp_pump(s);
		return true;
	};
	if (how == 2) { // SHUT_RDWR: both
		s.rlen = 0;
		s.fin_pending = true;
		tcp_pump(s);
		return true;
	};
	return false;
};

export fn tcp_input(src: u32, dst: u32, p: []u8) void = {
	if (len(p) < 20) {
		return;
	};
	const sport = rd16(p, 0);
	const dport = rd16(p, 2);
	const seq = rd32(p, 4);
	const ackv = rd32(p, 8);
	let doff = ((p[12] >> 4): size) * 4;
	if (doff < 20 || doff > len(p)) {
		doff = 20;
	};
	const flags = p[13];
	const peer_wnd = rd16(p, 14): u32;
	const payload = p[doff..];

	const idx = find_tcp(src, sport, dport);
	if (idx < 0) {
		if ((flags & F_SYN) != 0 && (flags & F_ACK) == 0) {
			const li = find_listener(dport);
			if (li >= 0) {
				const owner = socks[li: size].owner;
				const ci = sock_alloc(SK_STREAM, owner);
				if (ci >= 0) {
					const cs = &socks[ci: size];
					cs.lip = dst;
					cs.lport = dport;
					cs.bound = true;
					cs.rip = src;
					cs.rport = sport;
					cs.connected = true;
					cs.parent = li: i32;
					cs.iss = isn_next();
					cs.una = cs.iss;
					cs.nxt = cs.iss + 1;
					cs.rcv_nxt = seq + 1;
					const pm = parse_mss(p, doff);
					if (pm != 0 && pm < 1460) {
						cs.mss = pm;
					};
					cs.wnd = peer_wnd;
					cs.rto = 300;
					cs.rstamp = now_ms();
					cs.state = TS_SYNRCVD;
					_ = tcp_out(cs, cs.iss, F_SYN | F_ACK, nopay[0..0], true);
					return;
				};
			};
		};
		let a2 = seq + (len(payload): u32);
		if ((flags & (F_SYN | F_FIN)) != 0) {
			a2 += 1;
		};
		tcp_rst(dport, src, sport, ackv, a2);
		return;
	};

	const s = &socks[idx: size];
	if ((flags & F_RST) != 0) {
		// keep the slot marked closed so recv sees EOF, not a hang
		s.state = TS_CLOSED;
		s.fin_rcvd = true;
		return;
	};
	s.wnd = peer_wnd;

	if (s.state == TS_SYNSENT) {
		if ((flags & F_SYN) != 0 && (flags & F_ACK) != 0) {
			if (ackv == s.nxt) {
				s.rcv_nxt = seq + 1;
				const pm = parse_mss(p, doff);
				if (pm != 0 && pm < 1460) {
					s.mss = pm;
				};
				s.una = ackv;
				s.state = TS_ESTAB;
				_ = tcp_out(s, s.nxt, F_ACK, nopay[0..0], false);
				tcp_pump(s);
			};
		} else if ((flags & F_SYN) != 0) {
			s.rcv_nxt = seq + 1;
			s.state = TS_SYNRCVD;
			s.rstamp = now_ms();
			_ = tcp_out(s, s.iss, F_SYN | F_ACK, nopay[0..0], true);
		};
		return;
	};
	if (s.state == TS_SYNRCVD) {
		if ((flags & F_ACK) != 0 && ackv == s.nxt) {
			s.una = ackv;
			s.state = TS_ESTAB;
			s.retries = 0;
			s.rto = 300;
			const par = s.parent;
			if (par >= 0 && (par: size) < MAXSOCK && socks[par: size].used) {
				const ls = &socks[par: size];
				if (ls.acc_count < 4) {
					ls.accq[((ls.acc_head + ls.acc_count): size) % 4] = idx: i32;
					ls.acc_count += 1;
					return;
				};
			};
			s.used = false;
		};
		return;
	};

	// established-ish states
	let need_ack = false;
	if ((flags & F_ACK) != 0) {
		const fin_done = ack_process(s, ackv);
		if (fin_done && (s.state == TS_FINWAIT || s.state == TS_LASTACK)) {
			s.used = false;
			return;
		};
	};
	if (len(payload) > 0) {
		if (seq == s.rcv_nxt) {
			tcp_append(s, payload);
			need_ack = true;
		} else if (seq_lt(seq, s.rcv_nxt)) {
			// Retransmission overlapping what we hold: keep the part
			// past rcv_nxt, drop the part already received.
			const skip = (s.rcv_nxt - seq): size;
			if (skip < len(payload)) {
				tcp_append(s, payload[skip..]);
			};
			need_ack = true;
		} else if (!s.ooo_valid && len(payload) <= 4096) {
			// One segment early: hold it until the gap is filled.
			s.ooo_seq = seq;
			s.ooo_len = len(payload);
			s.ooo_fin = (flags & F_FIN) != 0;
			s.ooo_valid = true;
			sdata_put(s, 16384, payload);
			need_ack = true;
		} else {
			need_ack = true; // further ahead than we can hold: re-ack
		};
		tcp_drain_ooo(s);
	};
	if ((flags & F_FIN) != 0) {
		const finseq = seq + (len(payload): u32);
		if (finseq == s.rcv_nxt) {
			s.rcv_nxt += 1;
			s.fin_rcvd = true;
			if (s.state == TS_ESTAB) {
				s.state = TS_CLOSEWAIT;
			};
			need_ack = true;
		};
	};
	if (need_ack) {
		_ = tcp_out(s, s.nxt, F_ACK, nopay[0..0], false);
	};
	tcp_pump(s);
};

export fn tcp_timers() void = {
	let tmp: [1460]u8 = [0...];
	for (let i = 0z; i < MAXSOCK; i += 1) {
		let s = &socks[i];
		if (!s.used || s.kind != SK_STREAM || s.state == TS_CLOSED
				|| s.state == TS_LISTEN) {
			continue;
		};
		const now = now_ms();
		if (now - s.rstamp < s.rto: u64) {
			if (s.slen > 0
					&& (s.state == TS_ESTAB || s.state == TS_CLOSEWAIT
						|| s.state == TS_FINWAIT)) {
				tcp_pump(s);
			};
			continue;
		};
		if (s.retries >= 10) {
			s.used = false;
			continue;
		};
		s.retries += 1;
		s.rstamp = now;
		s.rto = (s.rto * 2): u32;
		if (s.rto > 8000) {
			s.rto = 8000;
		};
		if (s.state == TS_SYNSENT) {
			_ = tcp_out(s, s.iss, F_SYN, nopay[0..0], true);
		} else if (s.state == TS_SYNRCVD) {
			_ = tcp_out(s, s.iss, F_SYN | F_ACK, nopay[0..0], true);
		} else if (s.slen > 0) {
			let n = s.mss: size;
			if (n > s.slen) {
				n = s.slen;
			};
			sdata_get(s, s.shead, tmp[..n]);
			_ = tcp_out(s, s.una, F_ACK | F_PSH, tmp[..n], false);
		} else if (s.fin_sent) {
			_ = tcp_out(s, s.nxt - 1, F_ACK | F_FIN, nopay[0..0], false);
		};
	};
};
