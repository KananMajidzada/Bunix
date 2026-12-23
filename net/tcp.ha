def F_FIN: u8 = 0x01;
def F_SYN: u8 = 0x02;
def F_RST: u8 = 0x04;
def F_PSH: u8 = 0x08;
def F_ACK: u8 = 0x10;

def TW_MS: u64 = 30000;
def FIN_MS: u64 = 60000;
def MSS: u32 = 1460;
def RTO_FIRST: u32 = 1000;
def RTO_MIN: u32 = 300;
def RTO_MAX: u32 = 8000;
def MAXTRY: u8 = 10;

fn seq_lt(a: u32, b: u32) bool = ((a - b): i32) < 0;

fn space(s: *sock) size = RECVBUF - s.rlen;

fn advance(s: *sock, n: size) void = {
	s.rcv_nxt += n: u32;
	s.rlen += n;
	if (s.shut_rd) {
		s.rpos = (s.rpos + s.rlen) % RECVBUF;
		s.rlen = 0;
	};
};

fn ooo_drop(s: *sock, k: size) void = {
	s.nooo -= 1;
	s.ooo[k] = s.ooo[s.nooo];
};

fn ooo_add(s: *sock, from: u32, to: u32) void = {
	let lo = from;
	let hi = to;
	for (let k = 0z; k < s.nooo) {
		const e = s.ooo[k];
		if (seq_lt(hi, e.from) || seq_lt(e.to, lo)) {
			k += 1;
			continue;
		};
		lo = if (seq_lt(e.from, lo)) e.from else lo;
		hi = if (seq_lt(hi, e.to)) e.to else hi;
		ooo_drop(s, k);
		k = 0;
	};
	if (s.nooo < OOOQ) {
		s.ooo[s.nooo] = span { from = lo, to = hi };
		s.nooo += 1;
	};
};

fn ooo_drain(s: *sock) void = {
	for (let k = 0z; k < s.nooo) {
		const e = s.ooo[k];
		if (seq_lt(s.rcv_nxt, e.from)) {
			k += 1;
			continue;
		};
		if (seq_lt(s.rcv_nxt, e.to)) {
			advance(s, (e.to - s.rcv_nxt): size);
		};
		ooo_drop(s, k);
		k = 0;
	};
};

fn offered(s: *sock) u32 =
	if (seq_lt(s.rcv_nxt, s.adv)) s.adv - s.rcv_nxt else 0;

fn adv_wnd(s: *sock) u16 = {
	const old = offered(s);
	let w = space(s): u32;
	if (w < old + s.mss && w < (RECVBUF / 2): u32) {
		w = old;
	};
	s.adv = s.rcv_nxt + w;
	return w: u16;
};

fn tcp_out(s: *sock, seq: u32, flags: u8, n: size) bool = {
	const seg = seg_scratch();
	const syn = (flags & F_SYN) != 0;
	const hdrlen: size = if (syn) 24 else 20;
	wr16(seg, 0, s.lport);
	wr16(seg, 2, s.rport);
	wr32(seg, 4, seq);
	wr32(seg, 8, if ((flags & F_ACK) != 0) s.rcv_nxt else 0);
	seg[12] = ((hdrlen / 4): u8) << 4;
	seg[13] = flags;
	wr16(seg, 14, adv_wnd(s));
	wr32(seg, 16, 0);
	if (syn) {
		wr16(seg, 20, 0x0204);
		wr16(seg, 22, MSS: u16);
	};
	if (n > 0) {
		sdata_get(s, s.shead + (seq - s.una): size,
			seg[hdrlen..hdrlen + n]);
	};
	const whole = seg[..hdrlen + n];
	wr16(seg, 16, pseudo_csum(s.lip, s.rip, 6, len(whole), whole));
	return ip_send_from(s.lip, s.rip, 6, whole);
};

fn tcp_ack(s: *sock) void = {
	_ = tcp_out(s, s.max, F_ACK, 0);
};

fn tcp_rst(our_ip: u32, sport: u16, dstip: u32, dport: u16, seq: u32,
		ackv: u32, with_ack: bool) void = {
	const seg = seg_scratch();
	wr16(seg[..], 0, sport);
	wr16(seg[..], 2, dport);
	wr32(seg[..], 4, seq);
	wr32(seg[..], 8, ackv);
	seg[12] = 0x50;
	seg[13] = F_RST;
	if (with_ack) {
		seg[13] |= F_ACK;
	};
	wr16(seg[..], 14, 0);
	wr16(seg[..], 16, 0);
	wr16(seg[..], 18, 0);
	wr16(seg[..], 16, pseudo_csum(our_ip, dstip, 6, 20, seg[..20]));
	_ = ip_send_from(our_ip, dstip, 6, seg[..20]);
};

fn find_tcp(src: u32, sport: u16, dport: u16, dst: u32) i64 = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (s.used && s.kind == SK_STREAM && s.state != TS_LISTEN
				&& s.state != TS_CLOSED
				&& s.lport == dport && s.rip == src && s.rport == sport
				&& (s.lip == 0 || s.lip == dst)) {
			return i: i64;
		};
	};
	return -1;
};

fn find_listener(dport: u16, dst: u32) i64 = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (s.used && s.kind == SK_STREAM && s.state == TS_LISTEN
				&& s.lport == dport
				&& (s.lip == 0 || s.lip == dst)) {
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

fn sock_abort(i: size) void = {
	const s = &socks[i];
	if (s.owner == 0 || s.state == TS_SYNRCVD) {
		sock_free(i: i32);
		return;
	};
	s.state = TS_CLOSED;
	s.failed = true;
	s.slen = 0;
	s.rlen = if (s.fin_rcvd) s.rlen else 0;
	s.fin_pending = false;
	s.fin_sent = false;
};

fn sock_reset(i: size) void = {
	const s = &socks[i];
	tcp_rst(s.lip, s.lport, s.rip, s.rport, s.nxt, s.rcv_nxt, true);
	sock_abort(i);
};

fn time_wait(s: *sock) void = {
	s.state = TS_TIMEWAIT;
	s.rstamp = now_ms();
};

fn rtt_sample(s: *sock, ms: u32) void = {
	if (s.srtt == 0) {
		s.srtt = ms * 8;
		s.rttvar = ms * 2;
	} else {
		let d = (ms: i32) - (s.srtt / 8): i32;
		s.srtt = ((s.srtt: i32) + d): u32;
		if (d < 0) {
			d = -d;
		};
		s.rttvar = ((s.rttvar: i32) + d - (s.rttvar / 4): i32): u32;
	};
};

fn rto_reset(s: *sock) void = {
	let rto = if (s.srtt == 0) RTO_FIRST else s.srtt / 8 + s.rttvar;
	if (rto < RTO_MIN) {
		rto = RTO_MIN;
	} else if (rto > RTO_MAX) {
		rto = RTO_MAX;
	};
	s.rto = rto;
	s.retries = 0;
};

fn lost(s: *sock) void = {
	const flight = s.max - s.una;
	s.ssthresh = if (flight / 2 > 2 * s.mss) flight / 2 else 2 * s.mss;
	s.timing = false;
	s.dups = 0;
};

fn rewind(s: *sock) void = {
	s.nxt = s.una;
	if (s.fin_sent) {
		s.fin_sent = false;
		s.fin_pending = true;
	};
};

fn ack_process(s: *sock, ackv: u32) void = {
	const now = now_ms();
	if (s.timing && !seq_lt(ackv, s.rtseq)) {
		s.timing = false;
		rtt_sample(s, (now - s.rtstamp): u32);
	};
	const acked = ackv - s.una;
	const n = if ((acked: size) > s.slen) s.slen else acked: size;
	s.una = ackv;
	if (seq_lt(s.nxt, ackv)) {
		s.nxt = ackv;
	};
	s.shead += n;
	s.slen -= n;
	if (s.slen == 0) {
		s.shead = 0;
	};
	s.dups = 0;
	s.rstamp = now;
	rto_reset(s);
	if (s.cwnd < s.ssthresh) {
		s.cwnd += acked;
	} else {
		s.cwnd += s.mss * s.mss / s.cwnd + 1;
	};
	if (s.cwnd > (SENDBUF: u32) * 2) {
		s.cwnd = (SENDBUF: u32) * 2;
	};
};

fn tcp_pump(s: *sock) void = {
	if (s.state != TS_ESTAB && s.state != TS_FINWAIT
			&& s.state != TS_CLOSEWAIT && s.state != TS_LASTACK) {
		return;
	};
	const win = if (s.wnd < s.cwnd) s.wnd else s.cwnd;
	for (true) {
		const sent = s.nxt - s.una;
		if ((sent: size) >= s.slen || sent >= win) {
			break;
		};
		const left = s.slen: u32 - sent;
		let n = if (left < s.mss) left else s.mss;
		if (n > win - sent) {
			if (sent > 0) {
				break;
			};
			n = win;
		};
		if (!tcp_out(s, s.nxt, F_ACK | F_PSH, n: size)) {
			break;
		};
		sent_to(s, n);
	};
	if (s.fin_pending && s.slen == 0
			&& tcp_out(s, s.nxt, F_ACK | F_FIN, 0)) {
		s.fin_sent = true;
		s.fin_used = true;
		s.fin_pending = false;
		sent_to(s, 1);
	};
};

fn sent_to(s: *sock, n: u32) void = {
	if (s.nxt == s.una) {
		s.rstamp = now_ms();
	};
	s.nxt += n;
	if (seq_lt(s.max, s.nxt)) {
		s.max = s.nxt;
		if (!s.timing) {
			s.timing = true;
			s.rtseq = s.nxt;
			s.rtstamp = now_ms();
		};
	};
};

fn tcp_open(s: *sock, ip: u32, port: u16, state: u8) void = {
	s.rip = ip;
	s.rport = port;
	s.connected = true;
	s.iss = random32();
	s.una = s.iss;
	s.nxt = s.iss + 1;
	s.max = s.nxt;
	s.cwnd = 4 * MSS;
	s.ssthresh = SENDBUF: u32 * 2;
	s.rto = RTO_FIRST;
	s.rstamp = now_ms();
	s.timing = true;
	s.rtseq = s.nxt;
	s.rtstamp = s.rstamp;
	s.state = state;
};

fn tcp_connect_sock(s: *sock, ip: u32, port: u16) bool = {
	if (s.state != TS_CLOSED || s.failed || port == 0 || !routable(ip)
			|| ip_broadcast(ip) || !nic_link()) {
		return false;
	};
	_ = sock_ephemeral(s);
	if (s.lip == 0) {
		s.lip = myip;
	};
	tcp_open(s, ip, port, TS_SYNSENT);
	_ = tcp_out(s, s.iss, F_SYN, 0);
	return true;
};

export fn tcp_send(s: *sock, data: []u8) i64 = {
	if (s.state == TS_SYNSENT || s.state == TS_SYNRCVD) {
		return SOCK_AGAIN;
	};
	if (s.state != TS_ESTAB && s.state != TS_CLOSEWAIT) {
		return SOCK_DEAD;
	};
	if (len(data) == 0) {
		return 0;
	};
	if (s.slen >= SENDBUF) {
		return SOCK_AGAIN;
	};
	if (s.shead > 0) {
		for (let i = 0z; i < s.slen; i += 1) {
			sdata_set(s, i, sdata_byte(s, s.shead + i));
		};
		s.shead = 0;
	};
	let n = len(data);
	if (n > SENDBUF - s.slen) {
		n = SENDBUF - s.slen;
	};
	sdata_put(s, s.slen, data[..n]);
	s.slen += n;
	tcp_pump(s);
	return n: i64;
};

export fn tcp_recv(s: *sock, buf: []u8) i64 = {
	if (s.shut_rd) {
		return 0;
	};
	if (s.rlen > 0) {
		let n = s.rlen;
		if (n > len(buf)) {
			n = len(buf);
		};
		for (let i = 0z; i < n; i += 1) {
			buf[i] = sdata_byte(s, SENDBUF + (s.rpos + i) % RECVBUF);
		};
		s.rpos = (s.rpos + n) % RECVBUF;
		s.rlen -= n;
		const open = s.state == TS_ESTAB || s.state == TS_FINWAIT;
		if (open && space(s): u32 >= offered(s) + 2 * s.mss) {
			tcp_ack(s);
		};
		return n: i64;
	};
	if (s.fin_rcvd) {
		return 0;
	};
	if (s.state == TS_CLOSED || s.state == TS_LISTEN) {
		return SOCK_DEAD;
	};
	return SOCK_AGAIN;
};

fn shut_wr(s: *sock) void = {
	if (s.state == TS_ESTAB) {
		s.state = TS_FINWAIT;
	} else if (s.state == TS_CLOSEWAIT) {
		s.state = TS_LASTACK;
	} else {
		return;
	};
	s.fin_pending = true;
	tcp_pump(s);
};

fn sock_release(i: size) void = {
	const s = &socks[i];
	if (s.kind != SK_STREAM || s.state == TS_LISTEN
			|| s.state == TS_CLOSED || s.state == TS_SYNSENT
			|| s.state == TS_SYNRCVD) {
		sock_free(i: i32);
		return;
	};
	s.owner = 0;
	if (s.rlen > 0) {
		sock_reset(i);
		return;
	};
	shut_wr(s);
	if (s.state == TS_FINWAIT && s.una == s.max) {
		s.rstamp = now_ms();
	};
};

export fn sock_close(i: i32) bool = {
	match (sock_mine(i)) {
	case *sock =>
		sock_release(i: size);
		return true;
	case void =>
		return false;
	};
};

export fn sock_shutdown(i: i32, how: u64) bool = {
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return false;
	};
	if (s.kind != SK_STREAM) {
		return true;
	};
	if (how == 0 || how == 2) {
		s.shut_rd = true;
		advance(s, 0);
	};
	if (how == 1 || how == 2) {
		shut_wr(s);
	};
	return true;
};

export fn sock_listen(i: i32, backlog: u32) bool = {
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return false;
	};
	if (s.kind != SK_STREAM || !s.bound || s.state != TS_CLOSED
			|| s.failed) {
		return false;
	};
	s.state = TS_LISTEN;
	s.backlog = if (backlog == 0) 1 else backlog;
	if (s.backlog > (ACCQ: u32)) {
		s.backlog = ACCQ: u32;
	};
	return true;
};

export fn sock_accept(i: i32) i32 = {
	poll();
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return -1;
	};
	if (s.state != TS_LISTEN) {
		return -1;
	};
	for (s.acc_count > 0) {
		const ci = s.accq[s.acc_head];
		s.acc_head = (s.acc_head + 1) % (ACCQ: u8);
		s.acc_count -= 1;
		const c = &socks[ci: size];
		if (c.used && c.parent == i) {
			c.parent = -1;
			return ci;
		};
	};
	return -1;
};

export fn sock_connect(i: i32, ip: u32, port: u16) bool = {
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return false;
	};
	if (s.kind == SK_STREAM) {
		return tcp_connect_sock(s, ip, port);
	};
	if (ip == 0) {
		s.connected = false;
		return s.kind == SK_RAWICMP || port == 0;
	};
	if (s.kind == SK_DGRAM) {
		if (port == 0) {
			return false;
		};
		_ = sock_ephemeral(s);
		s.rport = port;
	};
	s.rip = ip;
	s.connected = true;
	return true;
};

fn tcp_accept_syn(li: size, src: u32, dst: u32, p: []u8, doff: size) void = {
	const l = &socks[li];
	let waiting = 0u32;
	for (let k = 0z; k < MAXSOCK; k += 1) {
		if (socks[k].used && socks[k].parent == li: i32) {
			waiting += 1;
		};
	};
	if (waiting >= l.backlog) {
		return;
	};
	const ci = sock_alloc(SK_STREAM, l.owner);
	if (ci < 0) {
		return;
	};
	const s = &socks[ci: size];
	s.lip = dst;
	s.lport = l.lport;
	s.bound = true;
	s.parent = li: i32;
	tcp_open(s, src, rd16(p, 0), TS_SYNRCVD);
	syn_take(s, p, doff);
	_ = tcp_out(s, s.iss, F_SYN | F_ACK, 0);
};

fn syn_take(s: *sock, p: []u8, doff: size) void = {
	const mss = parse_mss(p, doff);
	if (mss != 0) {
		s.mss = if (mss < MSS) mss else MSS;
	};
	s.rcv_nxt = rd32(p, 4) + 1;
	s.adv = s.rcv_nxt;
	s.wl1 = rd32(p, 4);
	s.wl2 = rd32(p, 8);
	s.wnd = rd16(p, 14): u32;
};

export fn tcp_input(src: u32, dst: u32, p: []u8) void = {
	if (len(p) < 20) {
		return;
	};
	const doff = ((p[12] >> 4): size) * 4;
	if (doff < 20 || doff > len(p)) {
		return;
	};
	if (pseudo_csum(src, dst, 6, len(p), p) != 0) {
		return;
	};
	if (dst == 0 || ip_broadcast(dst) || (dst >> 28) == 0xE
			|| src == 0 || ip_broadcast(src) || (src >> 28) == 0xE) {
		return;
	};
	const sport = rd16(p, 0);
	const dport = rd16(p, 2);
	const seq = rd32(p, 4);
	const ackv = rd32(p, 8);
	const flags = p[13];

	const idx = find_tcp(src, sport, dport, dst);
	if (idx >= 0) {
		tcp_segment(idx: size, p, doff);
		return;
	};
	if ((flags & F_RST) != 0) {
		return;
	};
	if ((flags & (F_SYN | F_ACK)) == F_SYN) {
		const li = find_listener(dport, dst);
		if (li >= 0) {
			tcp_accept_syn(li: size, src, dst, p, doff);
			return;
		};
	};
	if ((flags & F_ACK) != 0) {
		tcp_rst(dst, dport, src, sport, ackv, 0, false);
	} else {
		let end = seq + (len(p) - doff): u32;
		if ((flags & (F_SYN | F_FIN)) != 0) {
			end += 1;
		};
		tcp_rst(dst, dport, src, sport, 0, end, true);
	};
};

fn tcp_synsent(i: size, p: []u8, doff: size) void = {
	const s = &socks[i];
	const flags = p[13];
	const acked = (flags & F_ACK) != 0;
	const good = rd32(p, 8) == s.nxt;
	if (acked && !good) {
		if ((flags & F_RST) == 0) {
			tcp_rst(s.lip, s.lport, s.rip, s.rport, rd32(p, 8), 0,
				false);
		};
		return;
	};
	if ((flags & F_RST) != 0) {
		if (acked) {
			sock_abort(i);
		};
		return;
	};
	if ((flags & F_SYN) == 0) {
		return;
	};
	syn_take(s, p, doff);
	if (acked) {
		s.state = TS_ESTAB;
		ack_process(s, s.nxt);
		s.cwnd = 4 * MSS;
		tcp_ack(s);
		return;
	};
	s.state = TS_SYNRCVD;
	_ = tcp_out(s, s.iss, F_SYN | F_ACK, 0);
};

fn tcp_established(i: size) bool = {
	const s = &socks[i];
	s.state = TS_ESTAB;
	if (s.parent < 0) {
		return true;
	};
	const l = &socks[s.parent: size];
	if (!l.used || l.state != TS_LISTEN
			|| l.acc_count: size >= ACCQ) {
		sock_reset(i);
		return false;
	};
	l.accq[((l.acc_head + l.acc_count): size) % ACCQ] = i: i32;
	l.acc_count += 1;
	return true;
};

fn tcp_segment(i: size, p: []u8, doff: size) void = {
	const s = &socks[i];
	if (s.state == TS_SYNSENT) {
		tcp_synsent(i, p, doff);
		return;
	};
	const flags = p[13];
	let seq = rd32(p, 4);
	const ackv = rd32(p, 8);
	const wnd = rd16(p, 14): u32;
	let data = p[doff..];
	const end = seq + len(data): u32;
	const off = seq - s.rcv_nxt;
	const window = offered(s);

	if ((flags & F_RST) != 0) {
		if (off == 0 || off < window) {
			sock_abort(i);
		};
		return;
	};
	if ((flags & F_SYN) != 0) {
		if (s.state == TS_SYNRCVD && seq + 1 == s.rcv_nxt) {
			_ = tcp_out(s, s.iss, F_SYN | F_ACK, 0);
		} else {
			tcp_ack(s);
		};
		return;
	};
	if ((flags & F_ACK) == 0) {
		return;
	};
	if (seq_lt(s.max, ackv)) {
		tcp_ack(s);
		return;
	};
	if (s.state == TS_SYNRCVD) {
		if (ackv != s.nxt) {
			return;
		};
		ack_process(s, ackv);
		s.cwnd = 4 * MSS;
		if (!tcp_established(i)) {
			return;
		};
	} else if (seq_lt(s.una, ackv)) {
		ack_process(s, ackv);
	} else if (ackv == s.una) {
		s.retries = 0;
		if (len(data) == 0 && wnd == s.wnd && wnd != 0
				&& s.max != s.una && (flags & F_FIN) == 0) {
			s.dups += 1;
			if (s.dups == 3) {
				lost(s);
				s.cwnd = s.ssthresh;
				s.dups = 3;
				rewind(s);
			};
		};
	};
	if (seq_lt(s.wl1, seq) || (s.wl1 == seq && !seq_lt(ackv, s.wl2))) {
		if (s.wnd == 0 && wnd > 0) {
			rto_reset(s);
		};
		s.wnd = wnd;
		s.wl1 = seq;
		s.wl2 = ackv;
	};
	if (s.fin_used && s.una == s.max) {
		s.fin_sent = false;
		s.fin_pending = false;
		if (s.state == TS_LASTACK) {
			s.state = TS_CLOSED;
			if (s.owner == 0) {
				sock_free(i: i32);
			};
			return;
		};
	};

	const fin = (flags & F_FIN) != 0;
	if (len(data) > 0 || fin) {
		if (s.owner == 0 && len(data) > 0 && seq_lt(s.rcv_nxt, end)
				&& s.state != TS_TIMEWAIT) {
			sock_reset(i);
			return;
		};
		tcp_take(s, seq, data, fin);
		if (s.fin_rcvd && s.state == TS_ESTAB) {
			s.state = TS_CLOSEWAIT;
		};
		tcp_ack(s);
	};
	if (s.state == TS_FINWAIT && s.fin_rcvd && !s.fin_sent
			&& !s.fin_pending) {
		time_wait(s);
		return;
	};
	tcp_pump(s);
};

fn tcp_take(s: *sock, at: u32, bytes: []u8, fin: bool) void = {
	if (s.fin_rcvd) {
		return;
	};
	let seq = at;
	let data = bytes;
	const end = at + len(data): u32;
	if (seq_lt(end, s.rcv_nxt)) {
		return;
	};
	if (seq_lt(seq, s.rcv_nxt)) {
		data = data[(s.rcv_nxt - seq): size..];
		seq = s.rcv_nxt;
	};
	const off = (seq - s.rcv_nxt): size;
	const room = space(s);
	if (off > room) {
		return;
	};
	if (fin) {
		s.fin_seen = true;
		s.finseq = end;
	};
	if (len(data) > room - off) {
		data = data[..room - off];
	};
	const base = s.rpos + s.rlen + off;
	for (let k = 0z; k < len(data); k += 1) {
		sdata_set(s, SENDBUF + (base + k) % RECVBUF, data[k]);
	};
	if (off == 0) {
		advance(s, len(data));
		ooo_drain(s);
	} else if (len(data) > 0) {
		ooo_add(s, seq, seq + len(data): u32);
	};
	if (s.fin_seen && s.rcv_nxt == s.finseq) {
		s.rcv_nxt += 1;
		s.fin_rcvd = true;
	};
};

fn tcp_timer(i: size) void = {
	const s = &socks[i];
	const now = now_ms();
	if (s.state == TS_TIMEWAIT) {
		if (now - s.rstamp >= TW_MS) {
			if (s.owner == 0) {
				sock_free(i: i32);
			} else {
				s.state = TS_CLOSED;
			};
		};
		return;
	};
	if (s.state == TS_CLOSED || s.state == TS_LISTEN) {
		return;
	};
	const idle = s.una == s.max;
	const probe = idle && s.slen > 0 && s.wnd == 0;
	if (idle && !probe) {
		if (s.owner == 0 && s.state == TS_FINWAIT && !s.fin_pending
				&& s.slen == 0 && now - s.rstamp >= FIN_MS) {
			sock_free(i: i32);
			return;
		};
		tcp_pump(s);
		return;
	};
	if (now - s.rstamp < s.rto) {
		return;
	};
	if (s.retries >= MAXTRY) {
		sock_abort(i);
		return;
	};
	s.retries += 1;
	s.rstamp = now;
	s.rto = if (s.rto * 2 > RTO_MAX) RTO_MAX else s.rto * 2;
	if (s.state == TS_SYNSENT) {
		_ = tcp_out(s, s.iss, F_SYN, 0);
	} else if (s.state == TS_SYNRCVD) {
		_ = tcp_out(s, s.iss, F_SYN | F_ACK, 0);
	} else if (probe || s.wnd == 0) {
		_ = tcp_out(s, s.una - 1, F_ACK, 0);
	} else {
		lost(s);
		s.cwnd = s.mss;
		rewind(s);
		tcp_pump(s);
	};
};

export fn tcp_timers() void = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		if (socks[i].used && socks[i].kind == SK_STREAM) {
			tcp_timer(i);
		};
	};
};
