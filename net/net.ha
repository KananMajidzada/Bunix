use architecture;
use mem;
use sched;

// IPv4 networking: config, ARP, sockets. Protocols live in ip/udp/tcp.ha.

export def SK_STREAM: u8 = 1;
export def SK_DGRAM: u8 = 2;
export def SK_RAWICMP: u8 = 3;

export def TS_CLOSED: u8 = 0;
export def TS_LISTEN: u8 = 1;
export def TS_SYNSENT: u8 = 2;
export def TS_SYNRCVD: u8 = 3;
export def TS_ESTAB: u8 = 4;
export def TS_FINWAIT: u8 = 5;
export def TS_CLOSEWAIT: u8 = 6;
export def TS_LASTACK: u8 = 7;

export def MAXSOCK: size = 16;
def MAXARP: size = 16;
def SENDBUF: size = 8192;
def RECVBUF: size = 8192;
def DGRAMOFF: size = 8192;
def DGRAMSZ: size = 2048;

export type sock = struct {
	used: bool,
	owner: u64,
	kind: u8,
	state: u8,
	lip: u32,
	lport: u16,
	bound: bool,
	rip: u32,
	rport: u16,
	connected: bool,
	parent: i32,
	dq_head: u8,
	dq_count: u8,
	dlen: [4]u16,
	dsip: [4]u32,
	dsport: [4]u16,
	iss: u32,
	una: u32,
	nxt: u32,
	rcv_nxt: u32,
	wnd: u32,
	mss: u32,
	shead: size,
	slen: size,
	rpos: size,
	rlen: size,
	rstamp: u64,
	rto: u32,
	retries: u8,
	fin_pending: bool,
	fin_sent: bool,
	fin_rcvd: bool,
	ooo_seq: u32,
	ooo_len: size,
	ooo_valid: bool,
	ooo_fin: bool,
	data: uintptr,
	accq: [4]i32,
	acc_head: u8,
	acc_count: u8,
};

type mac6 = [6]u8;

type arpent = struct {
	used: bool,
	ip: u32,
	mac: mac6,
};

export let socks: [MAXSOCK]sock = [sock {
		used = false, owner = 0, kind = 0, state = 0,
		lip = 0, lport = 0, bound = false, rip = 0, rport = 0,
		connected = false, parent = -1, dq_head = 0, dq_count = 0,
		dlen = [0...], dsip = [0...], dsport = [0...],
		iss = 0, una = 0, nxt = 0, rcv_nxt = 0, wnd = 0, mss = 1460,
		shead = 0, slen = 0, rpos = 0, rlen = 0, rstamp = 0,
		rto = 300, retries = 0, fin_pending = false,
		fin_sent = false, fin_rcvd = false,
		ooo_seq = 0, ooo_len = 0, ooo_valid = false, ooo_fin = false,
		data = 0,
		accq = [0...], acc_head = 0, acc_count = 0,
	}...];
let arp: [MAXARP]arpent = [arpent { used = false, ip = 0, mac = [0...] }...];
let arp_rr: size = 0;

export let myip: u32 = 0x0A00020F;
export let mymask: u32 = 0xFFFFFF00;
export let mygw: u32 = 0x0A000202;
export let mydns: u32 = 0x0A000203;

let outbuf: [1600]u8 = [0...];
let segbuf: [1500]u8 = [0...];
let ipid: u16 = 1;
let ephport: u16 = 0xC000;

// Packets held while ARP for their next hop is outstanding, oldest first
// per slot; 1 marks a used slot. Four is enough for a SYN, a DNS query
// and an ACK to be in flight to the same neighbour at once.
let pend_used: [4]u8 = [0...];
let pend_pkts: [4][1500]u8 = [[0...]...];
let pend_lens: [4]size = [0...];
let pend_dsts: [4]u32 = [0...];
let pend_times: [4]u64 = [0...];

export fn rd16(b: []u8, off: size) u16 = {
	if (off + 2 > len(b)) {
		return 0;
	};
	return ((b[off]: u16) << 8) | (b[off + 1]: u16);
};

export fn rd32(b: []u8, off: size) u32 = {
	return ((rd16(b, off): u32) << 16) | (rd16(b, off + 2): u32);
};

export fn wr16(b: []u8, off: size, v: u16) void = {
	if (off + 2 > len(b)) {
		return;
	};
	b[off] = (v >> 8): u8;
	b[off + 1] = (v & 0xFF): u8;
};

export fn wr32(b: []u8, off: size, v: u32) void = {
	wr16(b, off, (v >> 16): u16);
	wr16(b, off + 2, (v & 0xFFFF): u16);
};

export fn csum(part: []u8, sum: u32) u32 = {
	let s = sum;
	let i = 0z;
	for (i + 2 <= len(part)) {
		s += rd16(part, i): u32;
		i += 2;
	};
	if (i < len(part)) {
		s += (part[i]: u32) << 8;
	};
	for ((s >> 16) != 0) {
		s = (s & 0xFFFF) + (s >> 16);
	};
	return s;
};

export fn csum_done(sum: u32) u16 = {
	return (~sum): u16;
};

export fn now_ms() u64 = architecture::millis();

fn arp_find(ip: u32) i64 = {
	for (let i = 0z; i < MAXARP; i += 1) {
		if (arp[i].used && arp[i].ip == ip) {
			return i: i64;
		};
	};
	return -1;
};

fn arp_learn(ip: u32, m: []u8) void = {
	if (ip == 0 || len(m) < 6) {
		return;
	};
	let idx = arp_find(ip);
	if (idx < 0) {
		let slot = 0z;
		let free_found = false;
		for (let i = 0z; i < MAXARP; i += 1) {
			if (!arp[i].used) {
				slot = i;
				free_found = true;
				break;
			};
		};
		if (!free_found) {
			slot = arp_rr;
			arp_rr = (arp_rr + 1) % MAXARP;
		};
		idx = slot: i64;
		arp[slot].used = true;
		arp[slot].ip = ip;
	};
	for (let i = 0z; i < 6; i += 1) {
		arp[idx: size].mac[i] = m[i];
	};
	for (let i = 0z; i < 4; i += 1) {
		if (pend_used[i] != 0 && pend_dsts[i] == ip) {
			pend_used[i] = 0;
			for (let k = 0z; k < 6; k += 1) {
				outbuf[k] = m[k];
				outbuf[6 + k] = nic_mac(k);
			};
			wr16(outbuf[..], 12, 0x0800);
			for (let j = 0z; j < pend_lens[i]; j += 1) {
				outbuf[14 + j] = pend_pkts[i][j];
			};
			_ = nic_tx(outbuf[..14 + pend_lens[i]]);
		};
	};
};

// Soft learning from an ordinary IP packet's sender. Some links (QEMU
// slirp) answer ARP for an address with one MAC but send IP replies from
// the router's MAC, so an existing entry must not be overwritten here and
// a MAC already owned by another address must not be claimed. ARP packets
// themselves still learn unconditionally through arp_learn.
fn arp_learn_soft(ip: u32, m: []u8) void = {
	if (arp_find(ip) >= 0) {
		return;
	};
	for (let i = 0z; i < MAXARP; i += 1) {
		if (!arp[i].used) {
			continue;
		};
		let same = true;
		for (let k = 0z; k < 6; k += 1) {
			if (arp[i].mac[k] != m[k]) {
				same = false;
				break;
			};
		};
		if (same) {
			return;
		};
	};
	arp_learn(ip, m);
};

fn arp_lookup(ip: u32) i64 = arp_find(ip);

fn arp_request(ip: u32) void = {
	for (let i = 0z; i < len(segbuf); i += 1) {
		segbuf[i] = 0;
	};
	wr16(segbuf[..], 0, 1);
	wr16(segbuf[..], 2, 0x0800);
	segbuf[4] = 6;
	segbuf[5] = 4;
	wr16(segbuf[..], 6, 1);
	for (let i = 0z; i < 6; i += 1) {
		segbuf[8 + i] = nic_mac(i);
	};
	wr32(segbuf[..], 14, myip);
	wr32(segbuf[..], 24, ip);
	let bcast: [6]u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];
	eth_send(bcast[..], 0x0806, segbuf[..28]);
};

fn arp_input(p: []u8) void = {
	if (len(p) < 28) {
		return;
	};
	const oper = rd16(p, 6);
	const spa = rd32(p, 14);
	const tpa = rd32(p, 24);
	arp_learn(spa, p[8..14]);
	if (oper == 1 && tpa == myip) {
		for (let i = 0z; i < len(segbuf); i += 1) {
			segbuf[i] = 0;
		};
		wr16(segbuf[..], 0, 1);
		wr16(segbuf[..], 2, 0x0800);
		segbuf[4] = 6;
		segbuf[5] = 4;
		wr16(segbuf[..], 6, 2);
		for (let i = 0z; i < 6; i += 1) {
			segbuf[8 + i] = nic_mac(i);
		};
		wr32(segbuf[..], 14, myip);
		for (let i = 0z; i < 6; i += 1) {
			segbuf[18 + i] = p[8 + i];
		};
		wr32(segbuf[..], 24, spa);
		eth_send(p[8..14], 0x0806, segbuf[..28]);
	};
};

//dstmac empty slice = broadcast.
export fn eth_send(dstmac: []u8, etype: u16, payload: []u8) bool = {
	if (len(payload) > 1500) {
		return false;
	};
	for (let i = 0z; i < 6; i += 1) {
		if (i < len(dstmac)) {
			outbuf[i] = dstmac[i];
		} else {
			outbuf[i] = 0xFF;
		};
		outbuf[6 + i] = nic_mac(i);
	};
	wr16(outbuf[..], 12, etype);
	for (let i = 0z; i < len(payload); i += 1) {
		outbuf[14 + i] = payload[i];
	};
	return nic_tx(outbuf[..14 + len(payload)]);
};

export fn ip_send(dst: u32, proto: u8, payload: []u8) bool = {
	if (len(payload) > 1480) {
		return false;
	};
	const tot = 20 + len(payload);
	for (let i = 0z; i < 20; i += 1) {
		outbuf[14 + i] = 0;
	};
	outbuf[14] = 0x45;
	wr16(outbuf[14..], 2, tot: u16);
	wr16(outbuf[14..], 4, ipid);
	ipid += 1;
	wr16(outbuf[14..], 6, 0x4000); // DF
	outbuf[14 + 8] = 64;
	outbuf[14 + 9] = proto;
	let ipsrc = myip;
	if (dst == 0x7F000001) {
		ipsrc = 0x7F000001;
	};
	wr32(outbuf[14..], 12, ipsrc);
	wr32(outbuf[14..], 16, dst);
	wr16(outbuf[14..], 10, csum_done(csum(outbuf[14..14 + 20], 0)));
	for (let i = 0z; i < len(payload); i += 1) {
		outbuf[14 + 20 + i] = payload[i];
	};
	if (dst == myip || dst == 0x7F000001) {
		ip_input(outbuf[14..14 + tot]);
		return true;
	};
	if (dst == 0xFFFFFFFF || dst == (myip | ~mymask)) {
		let bcast: [6]u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];
		return eth_send(bcast[..], 0x0800, outbuf[14..14 + tot]);
	};
	let hop = dst;
	if ((dst & mymask) != (myip & mymask) && mygw != 0) {
		hop = mygw;
	};
	const mi = arp_lookup(hop);
	if (mi >= 0) {
		for (let i = 0z; i < 6; i += 1) {
			outbuf[i] = arp[mi: size].mac[i];
		};
		for (let i = 0z; i < 6; i += 1) {
			outbuf[6 + i] = nic_mac(i);
		};
		wr16(outbuf[..], 12, 0x0800);
		return nic_tx(outbuf[..14 + tot]);
	};
	// ARP miss: keep the packet, ask, flush when the reply lands. A full
	// queue reports failure so TCP retransmits and UDP callers drop.
	for (let i = 0z; i < 4; i += 1) {
		if (pend_used[i] == 0) {
			for (let k = 0z; k < tot; k += 1) {
				pend_pkts[i][k] = outbuf[14 + k];
			};
			pend_lens[i] = tot;
			pend_dsts[i] = hop;
			pend_times[i] = now_ms();
			pend_used[i] = 1;
			arp_request(hop);
			return true;
		};
	};
	return false;
};

export fn seg_scratch() []u8 = segbuf[..];

export fn handle_frame(f: []u8) void = {
	if (len(f) < 14) {
		return;
	};
	const et = rd16(f, 12);
	if (et == 0x0806) {
		arp_input(f[14..]);
	} else if (et == 0x0800) {
		if (len(f) >= 14 + 20) {
			const ihl = ((f[14] & 0xF): size) * 4;
			if (ihl >= 20 && len(f) >= 14 + ihl) {
				const src = rd32(f[14..], 12);
				if ((src & mymask) == (myip & mymask)) {
					arp_learn_soft(src, f[6..12]);
				};
			};
		};
		ip_input(f[14..]);
	};
};

fn arp_retry() void = {
	for (let i = 0z; i < 4; i += 1) {
		if (pend_used[i] != 0 && now_ms() - pend_times[i] >= 1000) {
			const d = pend_dsts[i];
			const t = now_ms();
			for (let j = 0z; j < 4; j += 1) {
				if (pend_used[j] != 0 && pend_dsts[j] == d) {
					pend_times[j] = t;
				};
			};
			arp_request(d);
			break;
		};
	};
};

fn reap_dead() void = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		if (socks[i].used && socks[i].owner != 0
				&& !sched::alive(socks[i].owner: size)) {
			socks[i].used = false;
		};
	};
};

export fn poll() void = {
	if (!nic_present()) {
		return;
	};
	_ = nic_poll();
	arp_retry();
	tcp_timers();
	reap_dead();
};

export fn sock_alloc(kind: u8, owner: u64) i32 = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		if (!socks[i].used) {
			const data = mem::frames_alloc(5);
			if (data == 0) {
				return -1;
			};
			for (let k = 0z; k < 20480; k += 1) {
				*((data + (k: uintptr)): *u8) = 0;
			};
			socks[i] = sock {
				used = true, owner = owner, kind = kind, state = TS_CLOSED,
				lip = 0, lport = 0, bound = false, rip = 0, rport = 0,
				connected = false, parent = -1, dq_head = 0, dq_count = 0,
				dlen = [0...], dsip = [0...], dsport = [0...],
				iss = 0, una = 0, nxt = 0, rcv_nxt = 0, wnd = 0, mss = 1460,
				shead = 0, slen = 0, rpos = 0, rlen = 0, rstamp = 0,
				rto = 300, retries = 0, fin_pending = false,
				fin_sent = false, fin_rcvd = false,
				ooo_seq = 0, ooo_len = 0, ooo_valid = false,
				ooo_fin = false, data = data,
				accq = [0...], acc_head = 0, acc_count = 0,
			};
			return i: i32;
		};
	};
	return -1;
};

export fn sock_get(i: i32) *sock = {
	return &socks[i: size];
};

export fn sock_free(i: i32) void = {
	if (i < 0 || (i: size) >= MAXSOCK) {
		return;
	};
	socks[i: size].used = false;
};

export fn sock_create(kind: u8) i32 = {
	if (!nic_present()) {
		return -1;
	};
	if (kind != SK_STREAM && kind != SK_DGRAM && kind != SK_RAWICMP) {
		return -1;
	};
	return sock_alloc(kind, sched::current_id());
};

export fn sock_bind(i: i32, ip: u32, port: u16) bool = {
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used || port == 0) {
		return false;
	};
	socks[i: size].lip = ip;
	socks[i: size].lport = port;
	socks[i: size].bound = true;
	return true;
};

export fn sock_ephemeral(s: *sock) u16 = {
	if (s.lport != 0) {
		return s.lport;
	};
	ephport += 1;
	if (ephport < 0xC000) {
		ephport = 0xC000;
	};
	s.lport = ephport;
	s.bound = true;
	if (s.lip == 0) {
		s.lip = myip;
	};
	return s.lport;
};

export fn sdata_put(s: *sock, off: size, src: []u8) void = {
	for (let i = 0z; i < len(src); i += 1) {
		*((s.data + ((off + i): uintptr)): *u8) = src[i];
	};
};

export fn sdata_get(s: *sock, off: size, dst: []u8) void = {
	for (let i = 0z; i < len(dst); i += 1) {
		dst[i] = *((s.data + ((off + i): uintptr)): *u8);
	};
};

export fn sdata_byte(s: *sock, off: size) u8 = {
	return *((s.data + (off: uintptr)): *u8);
};

export fn sdata_set(s: *sock, off: size, v: u8) void = {
	*((s.data + (off: uintptr)): *u8) = v;
};

export fn sock_sendto(i: i32, data: []u8, ip: u32, port: u16) i64 = {
	poll();
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return -1;
	};
	const s = &socks[i: size];
	if (s.kind == SK_DGRAM) {
		let dip = ip;
		let dport = port;
		if (dip == 0) {
			dip = s.rip;
		};
		if (dport == 0) {
			dport = s.rport;
		};
		return udp_send(s, dip, dport, data);
	};
	if (s.kind == SK_RAWICMP) {
		return raw_send(s, ip, data);
	};
	return tcp_send(s, data);
};

export fn sock_recvfrom(i: i32, buf: []u8, ip_out: *u32, port_out: *u16) i64 = {
	poll();
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return -1;
	};
	const s = &socks[i: size];
	if (s.kind == SK_STREAM) {
		return tcp_recv(s, buf);
	};
	if (s.dq_count == 0) {
		return -1;
	};
	const slot = s.dq_head;
	let n = s.dlen[slot]: size;
	if (n > len(buf)) {
		n = len(buf);
	};
	sdata_get(s, DGRAMOFF + (slot: size) * DGRAMSZ, buf[..n]);
	*ip_out = s.dsip[slot];
	*port_out = s.dsport[slot];
	let keep = s.dlen[slot]: size;
	if (n < keep) {
		// consumed partly: keep the rest for the next read
		for (let k = 0z; k + n < keep; k += 1) {
			sdata_set(s, DGRAMOFF + (slot: size) * DGRAMSZ + k,
				sdata_byte(s, DGRAMOFF + (slot: size) * DGRAMSZ + n + k));
		};
	};
	s.dlen[slot] -= n: u16;
	if (s.dlen[slot] == 0) {
		s.dq_head = (slot + 1) % 4;
		s.dq_count -= 1;
	};
	return n: i64;
};

export fn sock_poll(i: i32, writable: bool) bool = {
	poll();
	if (i < 0 || (i: size) >= MAXSOCK || !socks[i: size].used) {
		return false;
	};
	const s = &socks[i: size];
	if (writable) {
		if (s.kind == SK_STREAM) {
			// A reset connection also wakes writers, so they fail at
			// once instead of waiting out a connect timeout.
			return (s.state == TS_ESTAB && s.slen < SENDBUF)
				|| (s.state == TS_CLOSED && s.fin_rcvd);
		};
		return true;
	};
	if (s.kind == SK_STREAM) {
		return s.rlen > 0 || s.fin_rcvd || s.state == TS_LISTEN;
	};
	return s.dq_count > 0;
};

fn tput(buf: []u8, pos: *size, txt: str) void = {
	const b = *(&txt: *[]u8);
	for (let i = 0z; i < len(b) && *pos < len(buf); i += 1) {
		buf[*pos] = b[i];
		*pos += 1;
	};
};

fn tputdec(buf: []u8, pos: *size, v: u64) void = {
	let tmp: [20]u8 = [0...];
	let n = 0z;
	let x = v;
	if (x == 0) {
		tmp[0] = ('0': u8);
		n = 1;
	};
	for (x != 0) {
		tmp[n] = ('0': u8) + ((x % 10): u8);
		n += 1;
		x /= 10;
	};
	for (let i = 0z; i < n && *pos < len(buf); i += 1) {
		buf[*pos] = tmp[n - 1 - i];
		*pos += 1;
	};
};

fn tputip(buf: []u8, pos: *size, ip: u32) void = {
	for (let i = 0u32; i < 4; i += 1) {
		if (i != 0) {
			tput(buf, pos, ".");
		};
		tputdec(buf, pos, ((ip >> (24u32 - 8u32 * i)) & 0xFF): u64);
	};
};

fn tputhex(buf: []u8, pos: *size, v: u8) void = {
	const hex = "0123456789abcdef";
	const b = *(&hex: *[]u8);
	if (*pos + 2 <= len(buf)) {
		buf[*pos] = b[(v >> 4): size];
		buf[*pos + 1] = b[(v & 0xF): size];
		*pos += 2;
	};
};

fn state_name(s: *sock) str = {
	if (s.kind == SK_DGRAM) {
		return "udp";
	};
	if (s.kind == SK_RAWICMP) {
		return "icmp";
	};
	if (s.state == TS_LISTEN) {
		return "listen";
	};
	if (s.state == TS_SYNSENT) {
		return "syn-sent";
	};
	if (s.state == TS_SYNRCVD) {
		return "syn-rcvd";
	};
	if (s.state == TS_ESTAB) {
		return "established";
	};
	if (s.state == TS_CLOSEWAIT) {
		return "close-wait";
	};
	if (s.state == TS_FINWAIT) {
		return "fin-wait";
	};
	if (s.state == TS_LASTACK) {
		return "last-ack";
	};
	return "closed";
};

export fn info_text(buf: []u8) size = {
	let pos = 0z;
	tput(buf, &pos, "addr ");
	tputip(buf, &pos, myip);
	tput(buf, &pos, " mask ");
	tputip(buf, &pos, mymask);
	tput(buf, &pos, " gw ");
	tputip(buf, &pos, mygw);
	tput(buf, &pos, " dns ");
	tputip(buf, &pos, mydns);
	tput(buf, &pos, "\nmac ");
	for (let i = 0z; i < 6; i += 1) {
		if (i != 0) {
			tput(buf, &pos, ":");
		};
		tputhex(buf, &pos, nic_mac(i));
	};
	tput(buf, &pos, " link ");
	if (!nic_present()) {
		tput(buf, &pos, "absent");
	} else if (nic_link()) {
		tput(buf, &pos, "up ");
		tputdec(buf, &pos, nic_speed());
	} else {
		tput(buf, &pos, "down");
	};
	tput(buf, &pos, "\nroute default via ");
	tputip(buf, &pos, mygw);
	tput(buf, &pos, "\n");
	for (let i = 0z; i < MAXARP; i += 1) {
		if (!arp[i].used) {
			continue;
		};
		tput(buf, &pos, "arp ");
		tputip(buf, &pos, arp[i].ip);
		tput(buf, &pos, " ");
		for (let k = 0z; k < 6; k += 1) {
			if (k != 0) {
				tput(buf, &pos, ":");
			};
			tputhex(buf, &pos, arp[i].mac[k]);
		};
		tput(buf, &pos, "\n");
	};
	for (let i = 0z; i < MAXSOCK; i += 1) {
		if (!socks[i].used) {
			continue;
		};
		tput(buf, &pos, "sock ");
		tputdec(buf, &pos, i: u64);
		tput(buf, &pos, " ");
		tput(buf, &pos, state_name(&socks[i]));
		tput(buf, &pos, " ");
		tputip(buf, &pos, socks[i].lip);
		tput(buf, &pos, ":");
		tputdec(buf, &pos, socks[i].lport: u64);
		tput(buf, &pos, " -> ");
		tputip(buf, &pos, socks[i].rip);
		tput(buf, &pos, ":");
		tputdec(buf, &pos, socks[i].rport: u64);
		tput(buf, &pos, "\n");
	};
	return pos;
};

export fn set_cfg(ip: u32, mask: u32, gw: u32, dns: u32) void = {
	const old = myip;
	if (ip != 0) {
		myip = ip;
	};
	if (mask != 0) {
		mymask = mask;
	};
	if (gw != 0) {
		mygw = gw;
	};
	if (dns != 0) {
		mydns = dns;
	};
	// A new address is announced with a gratuitous ARP, as on a real LAN.
	if (myip != old && myip != 0 && nic_present()) {
		arp_request(myip);
	};
};

fn parse_ip(data: []u8, at: *size) (u32, bool) = {
	let ip = 0u32;
	for (let part = 0; part < 4; part += 1) {
		let v = 0u32;
		let digits = 0;
		for (*at < len(data) && data[*at] >= ('0': u8) && data[*at] <= ('9': u8)) {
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

fn skip_sep(data: []u8, at: *size) void = {
	for (*at < len(data) && (data[*at] == (' ': u8) || data[*at] == ('\t': u8)
			|| data[*at] == ('\n': u8) || data[*at] == ('\r': u8))) {
		*at += 1;
	};
};

export fn cfg_write(data: []u8, off: u64) size = {
	_ = off;
	let at = 0z;
	skip_sep(data, &at);
	let ips: [4]u32 = [0...];
	let got = 0z;
	for (got < 4) {
		skip_sep(data, &at);
		if (at >= len(data)) {
			break;
		};
		const r = parse_ip(data, &at);
		if (!r.1) {
			break;
		};
		ips[got] = r.0;
		got += 1;
	};
	if (got == 0) {
		return 0;
	};
	set_cfg(ips[0], ips[1], ips[2], ips[3]);
	return len(data);
};

export fn cfg_read(buf: []u8, off: u64, n: size) size = {
	poll();
	let line: [64]u8 = [0...];
	let pos = 0z;
	tputip(line[..], &pos, myip);
	tput(line[..], &pos, " ");
	tputip(line[..], &pos, mymask);
	tput(line[..], &pos, " ");
	tputip(line[..], &pos, mygw);
	tput(line[..], &pos, " ");
	tputip(line[..], &pos, mydns);
	tput(line[..], &pos, "\n");
	if ((off: size) >= pos) {
		return 0;
	};
	let room = n;
	if (room > len(buf)) {
		room = len(buf);
	};
	let k = 0z;
	for (k < room && (off: size) + k < pos) {
		buf[k] = line[(off: size) + k];
		k += 1;
	};
	return k;
};

export fn netinfo_read(buf: []u8, off: u64, n: size) size = {
	poll();
	let tmp: [4096]u8 = [0...];
	const total = info_text(tmp[..]);
	if ((off: size) >= total) {
		return 0;
	};
	let room = n;
	if (room > len(buf)) {
		room = len(buf);
	};
	let k = 0z;
	for (k < room && (off: size) + k < total) {
		buf[k] = tmp[(off: size) + k];
		k += 1;
	};
	return k;
};

export fn init() bool = {
	const ok = nic_init();
	if (ok) {
		for (let i = 0z; i < 6; i += 1) {
			mac[i] = nic_mac(i);
		};
	};
	return ok;
};

export fn present() bool = nic_present();

export fn our_ip() u32 = myip;
