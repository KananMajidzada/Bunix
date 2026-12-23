use lib;
use rt;

// Copies between the keyboard/screen and a socket until the peer closes.
// Usage: nc [-u] host port | nc [-u] -l port
fn proxy(s: i64, udp_listen: bool, peer_ip: *u32, peer_port: *u16) void = {
	let acc: [512]u8 = [0...];
	let outn = 0z;
	let buf: [512]u8 = [0...];
	for (true) {
		if (rt::sigpending() != 0) {
			return;
		};
		let acted = false;
		const c = rt::readchr();
		if (c == 3) {
			return;
		};
		if (c != 0) {
			acted = true;
			acc[outn] = c;
			outn += 1;
			if (c == ('\n': u8) || outn >= len(acc)) {
				_ = rt::sock_sendto(s, acc[..outn], *peer_ip, *peer_port);
				outn = 0;
			};
		};
		if (rt::sock_poll(s, false)) {
			let sip = 0u32;
			let sport = 0u16;
			const n = rt::sock_recvfrom(s, buf[..], &sip, &sport);
			if (n == 0 || n == rt::SOCK_DEAD) {
				return;
			};
			if (n > 0) {
				acted = true;
				rt::write(buf[..n: size]);
				if (udp_listen) {
					*peer_ip = sip;
					*peer_port = sport;
				};
			};
		};
		if (!acted) {
			_ = rt::sleep_ms(5);
		};
	};
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const argb = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(argb, &words);
	let udp = false;
	let listen = false;
	let rest: [2][]u8 = [[]...];
	let nr = 0z;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (lib::str_eq(w, *(&"-u": *[]u8))) {
			udp = true;
		} else if (lib::str_eq(w, *(&"-l": *[]u8))) {
			listen = true;
		} else if (nr < 2) {
			rest[nr] = w;
			nr += 1;
		};
	};
	if ((listen && nr != 1) || (!listen && nr != 2)) {
		rt::println("usage: nc [-u] host port | nc [-u] -l port");
		rt::exit_with(1);
	};
	let port: u64 = 0;
	let have_port = false;
	if (listen) {
		if (lib::number(rest[0], &port) != 0 && port != 0 && port <= 65535) {
			have_port = true;
		};
	} else if (lib::number(rest[1], &port) != 0 && port != 0 && port <= 65535) {
		have_port = true;
	};
	if (!have_port) {
		rt::println("nc: bad port");
		rt::exit_with(1);
	};
	let peer_ip = 0u32;
	let peer_port = (port: u16);
	if (listen) {
		const s = rt::socket_new(if (udp) 2 else 1);
		if (s < 0 || !rt::sock_bind(s, 0, port)) {
			rt::println("nc: cannot bind");
			rt::exit_with(1);
		};
		if (udp) {
			proxy(s, true, &peer_ip, &peer_port);
			_ = rt::sock_close(s);
			return;
		};
		if (!rt::sock_listen(s, 4)) {
			rt::println("nc: cannot listen");
			rt::exit_with(1);
		};
		let conn: i64 = -1;
		for (conn < 0) {
			conn = rt::sock_accept(s);
			if (conn < 0) {
				_ = rt::sleep_ms(10);
			};
		};
		proxy(conn, false, &peer_ip, &peer_port);
		_ = rt::sock_close(conn);
		_ = rt::sock_close(s);
		return;
	};
	const r = lib::resolve(rest[0]);
	if (!r.1) {
		rt::print("nc: cannot resolve ");
		rt::println(*(&rest[0]: *str));
		rt::exit_with(1);
	};
	peer_ip = r.0;
	const s = rt::socket_new(if (udp) 2 else 1);
	if (s < 0) {
		rt::println("nc: no socket");
		rt::exit_with(1);
	};
	if (!rt::sock_connect(s, peer_ip, port)) {
		rt::println("nc: connect failed");
		rt::exit_with(1);
	};
	if (!udp && !lib::wait_writable(s, 10000)) {
		rt::println("nc: connect failed");
		rt::exit_with(1);
	};
	proxy(s, false, &peer_ip, &peer_port);
	_ = rt::sock_close(s);
};
