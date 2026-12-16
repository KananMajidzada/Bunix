use lib;
use rt;

// Sends ICMP echo requests to a host. Usage: ping [-c count] [-w secs] host.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	let count: u64 = 4;
	let timeout_ms: u64 = 2000;
	let host: []u8 = words[0][0..0];
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-c": *[]u8)) && i + 1 < n) {
			i += 1;
			let v: u64 = 0;
			if (lib::number(words[i], &v) != 0) {
				count = v;
			};
		} else if (lib::str_eq(w, *(&"-w": *[]u8)) && i + 1 < n) {
			i += 1;
			let v: u64 = 0;
			if (lib::number(words[i], &v) != 0) {
				timeout_ms = v * 1000;
			};
		} else if (w[0] != ('-': u8)) {
			host = w;
		};
	};
	if (len(host) == 0) {
		rt::println("usage: ping [-c count] [-w secs] host");
		rt::exit_with(1);
	};
	const r = lib::resolve(host);
	if (!r.1) {
		rt::print("ping: cannot resolve ");
		rt::println(*(&host: *str));
		rt::exit_with(1);
	};
	const s = rt::socket_new(3);
	if (s < 0) {
		rt::println("ping: no socket (is a NIC present?)");
		rt::exit_with(1);
	};
	let id = (rt::mypid() & 0xFFFF): u16;
	if (id == 0) {
		id = 0xB001;
	};
	rt::print("PING ");
	rt::write(host);
	rt::print(" (");
	lib::print_ip(r.0);
	rt::println("): 56 data bytes");
	let sent: u64 = 0;
	let got: u64 = 0;
	let seq: u64 = 0;
	for (count == 0 || seq < count) {
		let pkt: [64]u8 = [0...];
		for (let k = 0z; k < len(pkt); k += 1) {
			pkt[k] = 0;
		};
		pkt[0] = 8;
		pkt[1] = 0;
		pkt[4] = (id >> 8): u8;
		pkt[5] = (id & 0xFF): u8;
		pkt[6] = (seq >> 8): u8;
		pkt[7] = (seq & 0xFF): u8;
		const filler = "bunix-ping";
		const fb = *(&filler: *[]u8);
		for (let k = 0z; k + 8 < len(pkt); k += 1) {
			pkt[8 + k] = fb[k % len(fb)];
		};
		let c = lib::net_csum(pkt[..]);
		pkt[2] = (c >> 8): u8;
		pkt[3] = (c & 0xFF): u8;
		const start = rt::millis();
		const out = rt::sock_sendto(s, pkt[..], r.0, 0);
		sent += 1;
		if (out < 0) {
			rt::println("ping: send failed");
			seq += 1;
			continue;
		};
		let answered = false;
		let elapsed: u64 = 0;
		let bytes: u64 = 0;
		let from_ip = 0u32;
		let resp: [128]u8 = [0...];
		for (rt::millis() - start < timeout_ms && !answered) {
			if (rt::sock_poll(s, false)) {
				let sip = 0u32;
				let sport = 0u16;
				const m = rt::sock_recvfrom(s, resp[..], &sip, &sport);
				if (m >= 8 && resp[0] == 0 && resp[1] == 0
						&& resp[4] == pkt[4] && resp[5] == pkt[5]
						&& resp[6] == pkt[6] && resp[7] == pkt[7]) {
					answered = true;
					elapsed = rt::millis() - start;
					bytes = m: u64;
					from_ip = sip;
				};
			} else {
				_ = rt::sleep_ms(5);
			};
		};
		if (answered) {
			got += 1;
			rt::printnum(bytes);
			rt::print(" bytes from ");
			lib::print_ip(from_ip);
			rt::print(": seq=");
			rt::printnum(seq);
			rt::print(" time=");
			rt::printnum(elapsed);
			rt::println("ms");
		} else {
			rt::print("request timeout for seq=");
			rt::printnum(seq);
			rt::println("");
		};
		seq += 1;
	};
	rt::print("--- ");
	rt::write(host);
	rt::println(" ping statistics");
	rt::printnum(sent);
	rt::print(" transmitted, ");
	rt::printnum(got);
	rt::println(" received");
	_ = rt::sock_close(s);
	if (got == 0) {
		rt::exit_with(1);
	};
};
