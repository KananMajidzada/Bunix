use architecture;
use mem;
use rt;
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
export def TS_TIMEWAIT: u8 = 8;

export def MAXSOCK: size = 32;
def MAXARP: size = 16;
def SENDBUF: size = 32768;
def RECVBUF: size = 32768;
def DGRAMS: size = 8;
def DGRAMSZ: size = 1536;
def ACCQ: size = 16;
def OOOQ: size = 8;
def PENDQ: size = 4;
export def SOCK_AGAIN: i64 = -1;
export def SOCK_DEAD: i64 = -2;
def ARP_TTL: u64 = 300000;

export type span = struct {
	from: u32,
	to: u32,
};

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
	failed: bool,
	parent: i32,
	dq_head: u8,
	dq_count: u8,
	dlen: [DGRAMS]u16,
	dsip: [DGRAMS]u32,
	dsport: [DGRAMS]u16,
	iss: u32,
	una: u32,
	nxt: u32,
	max: u32,
	rcv_nxt: u32,
	adv: u32,
	wnd: u32,
	wl1: u32,
	wl2: u32,
	mss: u32,
	shead: size,
	slen: size,
	rpos: size,
	rlen: size,
	ooo: [OOOQ]span,
	nooo: size,
	rstamp: u64,
	rto: u32,
	srtt: u32,
	rttvar: u32,
	timing: bool,
	rtseq: u32,
	rtstamp: u64,
	retries: u8,
	dups: u8,
	cwnd: u32,
	ssthresh: u32,
	fin_pending: bool,
	fin_sent: bool,
	fin_used: bool,
	fin_seen: bool,
	fin_rcvd: bool,
	finseq: u32,
	shut_rd: bool,
	data: uintptr,
	pages: u64,
	accq: [ACCQ]i32,
	acc_head: u8,
	acc_count: u8,
	backlog: u32,
};

type mac6 = [6]u8;

type arpent = struct {
	used: bool,
	ip: u32,
	mac: mac6,
	stamp: u64,
};

export let socks: [MAXSOCK]sock = [sock { ... }...];
let arp: [MAXARP]arpent =
	[arpent { used = false, ip = 0, mac = [0...], stamp = 0 }...];

export let myip: u32 = 0x0A00020F;
export let mymask: u32 = 0xFFFFFF00;
export let mygw: u32 = 0x0A000202;
export let mydns: u32 = 0x0A000203;

let outbuf: [1600]u8 = [0...];
let segbuf: [1500]u8 = [0...];
let ipid: u16 = 1;
let weak: u32 = 0x1234;

type pending = struct {
	used: bool,
	hop: u32,
	asked: u64,
	expire: u64,
	length: size,
	pkt: [1500]u8,
};

let pend: [PENDQ]pending = [pending { ... }...];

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

fn random32() u32 = {
	let b: [4]u8 = [0...];
	if (rt::getrandom(b[..])) {
		return rd32(b[..], 0);
	};
	weak += 0x9E37;
	return (now_ms(): u32) ^ (weak << 16 | weak);
};

fn arp_expired(e: *arpent) bool = {
	return now_ms() - e.stamp >= ARP_TTL;
};

fn arp_usable_ip(ip: u32) bool = {
	return ip != 0 && ip != 0xFFFFFFFF && (ip >> 28) != 0xE;
};

fn arp_usable_mac(m: []u8) bool = {
	if (len(m) < 6 || (m[0] & 1) != 0) {
		return false;
	};
	let any = false;
	for (let i = 0z; i < 6; i += 1) {
		if (m[i] != 0) {
			any = true;
		};
	};
	return any;
};

fn arp_find(ip: u32) i64 = {
	for (let i = 0z; i < MAXARP; i += 1) {
		if (!arp[i].used) {
			continue;
		};
		if (arp_expired(&arp[i])) {
			arp[i].used = false;
			continue;
		};
		if (arp[i].ip == ip) {
			return i: i64;
		};
	};
	return -1;
};

fn arp_expire() void = {
	for (let i = 0z; i < MAXARP; i += 1) {
		if (arp[i].used && arp_expired(&arp[i])) {
			arp[i].used = false;
		};
	};
};

fn arp_learn(ip: u32, m: []u8) void = {
	if (!arp_usable_ip(ip) || !arp_usable_mac(m)) {
		return;
	};
	let idx = arp_find(ip);
	if (idx < 0) {
		let slot = MAXARP;
		for (let i = 0z; i < MAXARP; i += 1) {
			if (!arp[i].used) {
				slot = i;
				break;
			};
		};
		if (slot == MAXARP) {
			slot = 0;
			for (let i = 1z; i < MAXARP; i += 1) {
				if (arp[i].stamp < arp[slot].stamp) {
					slot = i;
				};
			};
		};
		idx = slot: i64;
		arp[slot].used = true;
		arp[slot].ip = ip;
	};
	for (let i = 0z; i < 6; i += 1) {
		arp[idx: size].mac[i] = m[i];
	};
	arp[idx: size].stamp = now_ms();
	for (let k = 0z; k < PENDQ; k += 1) {
		const q = &pend[k];
		if (q.used && q.hop == ip) {
			q.used = false;
			_ = eth_send(m, 0x0800, q.pkt[..q.length]);
		};
	};
};

fn arp_hold(hop: u32, pkt: []u8) void = {
	let q = &pend[0];
	let asked = false;
	for (let k = 0z; k < PENDQ; k += 1) {
		asked ||= pend[k].used && pend[k].hop == hop;
		if (!pend[k].used || (q.used && pend[k].expire < q.expire)) {
			q = &pend[k];
		};
	};
	const now = now_ms();
	q.used = true;
	q.hop = hop;
	q.asked = now;
	q.expire = now + 5000;
	q.length = len(pkt);
	for (let i = 0z; i < len(pkt); i += 1) {
		q.pkt[i] = pkt[i];
	};
	if (!asked) {
		arp_request(hop);
	};
};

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
	if (rd16(p, 0) != 1 || rd16(p, 2) != 0x0800 || p[4] != 6 || p[5] != 4) {
		return;
	};
	const oper = rd16(p, 6);
	if (oper != 1 && oper != 2) {
		return;
	};
	const spa = rd32(p, 14);
	const tpa = rd32(p, 24);
	if (!arp_usable_ip(spa) || !arp_usable_mac(p[8..14])) {
		return;
	};
	if (myip == 0 || tpa != myip) {
		return;
	};
	if (oper == 2) {
		for (let i = 0z; i < 6; i += 1) {
			if (p[18 + i] != nic_mac(i)) {
				return;
			};
		};
	};
	arp_learn(spa, p[8..14]);
	if (oper == 1) {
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

export fn ip_broadcast(dst: u32) bool = {
	return dst == 0xFFFFFFFF
		|| (mymask != 0 && ~mymask > 1 && dst == (myip | ~mymask));
};

fn on_link(ip: u32) bool = (ip & mymask) == (myip & mymask);

fn routable(dst: u32) bool = {
	return dst != 0 && dst != myip && (dst >> 24) != 127
		&& (ip_broadcast(dst) || on_link(dst) || on_link(mygw));
};

export fn ip_send_from(src: u32, dst: u32, proto: u8, payload: []u8) bool = {
	if (!nic_link() || len(payload) > 1480 || !routable(dst)) {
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
	outbuf[14 + 8] = 64;
	outbuf[14 + 9] = proto;
	wr32(outbuf[14..], 12, src);
	wr32(outbuf[14..], 16, dst);
	wr16(outbuf[14..], 10, csum_done(csum(outbuf[14..14 + 20], 0)));
	for (let i = 0z; i < len(payload); i += 1) {
		outbuf[14 + 20 + i] = payload[i];
	};
	if (ip_broadcast(dst)) {
		let bcast: [6]u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];
		return eth_send(bcast[..], 0x0800, outbuf[14..14 + tot]);
	};
	const hop = if (on_link(dst)) dst else mygw;
	const mi = arp_find(hop);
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
	arp_hold(hop, outbuf[14..14 + tot]);
	return true;
};

export fn ip_send(dst: u32, proto: u8, payload: []u8) bool =
	ip_send_from(myip, dst, proto, payload);

export fn seg_scratch() []u8 = segbuf[..];

export fn handle_frame(f: []u8) void = {
	if (len(f) < 14) {
		return;
	};
	let ours = true;
	let bcast = true;
	for (let i = 0z; i < 6; i += 1) {
		ours &&= f[i] == nic_mac(i);
		bcast &&= f[i] == 0xFF;
	};
	if (!ours && !bcast) {
		return;
	};
	const et = rd16(f, 12);
	if (et == 0x0806) {
		arp_input(f[14..]);
	} else if (et == 0x0800) {
		ip_input(f[14..]);
	};
};

fn arp_retry() void = {
	const now = now_ms();
	for (let k = 0z; k < PENDQ; k += 1) {
		const q = &pend[k];
		if (q.used && now >= q.expire) {
			q.used = false;
		};
		if (q.used && now - q.asked >= 1000) {
			q.asked = now;
			arp_request(q.hop);
		};
	};
};

export fn reap_owner(owner: u64) void = {
	if (owner == 0) {
		return;
	};
	for (let i = 0z; i < MAXSOCK; i += 1) {
		if (socks[i].used && socks[i].owner == owner) {
			sock_release(i);
		};
	};
};

export fn poll() void = {
	if (!nic_present()) {
		return;
	};
	_ = nic_poll();
	arp_expire();
	arp_retry();
	tcp_timers();
};

fn sock_slot() size = {
	let old = MAXSOCK;
	for (let i = 0z; i < MAXSOCK; i += 1) {
		const s = &socks[i];
		if (!s.used) {
			return i;
		};
		if (s.state == TS_TIMEWAIT && s.owner == 0 && (old == MAXSOCK
				|| s.rstamp < socks[old].rstamp)) {
			old = i;
		};
	};
	if (old != MAXSOCK) {
		sock_free(old: i32);
	};
	return old;
};

export fn sock_alloc(kind: u8, owner: u64) i32 = {
	const i = sock_slot();
	if (i == MAXSOCK) {
		return -1;
	};
	const room = if (kind == SK_STREAM) SENDBUF + RECVBUF
		else DGRAMS * DGRAMSZ;
	const pages = (room / 4096): u64;
	const data = mem::frames_alloc(pages);
	if (data == 0) {
		return -1;
	};
	architecture::store64(data, 0, room / 8);
	socks[i] = sock {
		used = true,
		owner = owner,
		kind = kind,
		parent = -1,
		mss = 536,
		data = data,
		pages = pages,
		...
	};
	return i: i32;
};

fn sock_mine(i: i32) (*sock | void) = {
	if (i < 0 || (i: size) >= MAXSOCK) {
		return;
	};
	const s = &socks[i: size];
	if (s.used && s.owner == sched::current_id(): u64) {
		return s;
	};
};

export fn sock_free(i: i32) void = {
	if (i < 0 || (i: size) >= MAXSOCK) {
		return;
	};
	const s = &socks[i: size];
	if (!s.used) {
		return;
	};
	if (s.kind == SK_STREAM && s.state == TS_LISTEN) {
		for (let k = 0z; k < MAXSOCK; k += 1) {
			if (socks[k].used && socks[k].parent == i) {
				socks[k].owner = 0;
				sock_reset(k);
			};
		};
	};
	mem::release_run(s.data, s.pages);
	*s = sock { parent = -1, ... };
};

export fn sock_create(kind: u8) i32 = {
	if (!nic_present()) {
		return -1;
	};
	if (kind != SK_STREAM && kind != SK_DGRAM && kind != SK_RAWICMP) {
		return -1;
	};
	return sock_alloc(kind, sched::current_id(): u64);
};

export fn sock_bind(i: i32, ip: u32, port: u16) bool = {
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return false;
	};
	if (s.bound) {
		return false;
	};
	if (port == 0) {
		s.lip = ip;
		if (s.kind == SK_RAWICMP) {
			s.bound = true;
			return true;
		};
		_ = sock_ephemeral(s);
		return true;
	};
	for (let k = 0z; k < MAXSOCK; k += 1) {
		if (k == i: size || !socks[k].used) {
			continue;
		};
		const o = &socks[k];
		if (o.kind != s.kind || o.lport != port) {
			continue;
		};
		if (o.kind == SK_STREAM && (o.parent >= 0 || o.connected)) {
			continue;
		};
		if (o.lip == 0 || ip == 0 || o.lip == ip) {
			return false;
		};
	};
	s.lip = ip;
	s.lport = port;
	s.bound = true;
	return true;
};

fn port_used(port: u16) bool = {
	for (let i = 0z; i < MAXSOCK; i += 1) {
		if (socks[i].used && socks[i].lport == port) {
			return true;
		};
	};
	return false;
};

export fn sock_ephemeral(s: *sock) u16 = {
	if (s.lport != 0) {
		return s.lport;
	};
	let port = (random32() | 0xC000): u16;
	for (port_used(port)) {
		port = (port + 1) | 0xC000;
	};
	s.lport = port;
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
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return SOCK_DEAD;
	};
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
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return SOCK_DEAD;
	};
	if (s.kind == SK_STREAM) {
		return tcp_recv(s, buf);
	};
	if (s.dq_count == 0) {
		return SOCK_AGAIN;
	};
	const slot = s.dq_head;
	let n = s.dlen[slot]: size;
	if (n > len(buf)) {
		n = len(buf);
	};
	sdata_get(s, (slot: size) * DGRAMSZ, buf[..n]);
	*ip_out = s.dsip[slot];
	*port_out = s.dsport[slot];
	s.dlen[slot] = 0;
	s.dq_head = (slot + 1) % (DGRAMS: u8);
	s.dq_count -= 1;
	return n: i64;
};

fn dgram_put(s: *sock, src: u32, sport: u16, p: []u8) void = {
	if (s.dq_count: size >= DGRAMS) {
		return;
	};
	const slot = ((s.dq_head + s.dq_count): size) % DGRAMS;
	sdata_put(s, slot * DGRAMSZ, p);
	s.dlen[slot] = len(p): u16;
	s.dsip[slot] = src;
	s.dsport[slot] = sport;
	s.dq_count += 1;
};

export fn sock_poll(i: i32, writable: bool) bool = {
	poll();
	const s = match (sock_mine(i)) {
	case let s: *sock =>
		yield s;
	case void =>
		return false;
	};
	if (s.kind != SK_STREAM) {
		return writable || s.dq_count > 0;
	};
	if (writable) {
		return (s.state == TS_ESTAB || s.state == TS_CLOSEWAIT)
			&& s.slen < SENDBUF;
	};
	if (s.state == TS_LISTEN) {
		return s.acc_count > 0;
	};
	return s.rlen > 0 || s.fin_rcvd || s.failed;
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
	if (s.state == TS_TIMEWAIT) {
		return "time-wait";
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
		tput(buf, &pos, "up");
	} else {
		tput(buf, &pos, "down");
	};
	tput(buf, &pos, "\nroute default via ");
	tputip(buf, &pos, mygw);
	tput(buf, &pos, "\n");
	for (let i = 0z; i < MAXARP; i += 1) {
		if (!arp[i].used || arp_expired(&arp[i])) {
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
	if (ip != 0 && ip != myip) {
		myip = ip;
		for (let i = 0z; i < MAXARP; i += 1) {
			arp[i].used = false;
		};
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
			if (v > 255) {
				return (0, false);
			};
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

export fn init() bool = nic_init();

export fn our_ip() u32 = myip;
