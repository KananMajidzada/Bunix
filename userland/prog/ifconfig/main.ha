use lib;
use rt;

// Prints the interface configuration, or sets it:
// ifconfig [addr [mask [gw [dns]]]]
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(arg, &words);
	if (n > 0 && lib::str_eq(words[0], *(&"dhcp": *[]u8))) {
		rt::println("run dhcp to configure from a DHCP server");
		return;
	};
	if (n > 4) {
		rt::println("usage: ifconfig [addr [mask [gw [dns]]]]");
		rt::exit_with(1);
	};
	let fields: [4]u32 = [0...];
	for (let i = 0z; i < 4; i += 1) {
		fields[i] = 0;
	};
	for (let i = 0z; i < n; i += 1) {
		const r = lib::parse_ip(words[i]);
		if (!r.1) {
			rt::print("ifconfig: bad address: ");
			rt::println(*(&words[i]: *str));
			rt::exit_with(1);
		};
		fields[i] = r.0;
	};
	if (n > 0) {
		rt::netset(fields[0], fields[1], fields[2], fields[3]);
	};
	let buf: [2048]u8 = [0...];
	const m = rt::netinfo(buf[..]);
	rt::write(buf[..m]);
};
