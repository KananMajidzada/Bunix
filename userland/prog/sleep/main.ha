use lib;
use posix;
use rt;

// Waits for the given number of seconds.
export @symbol("main") fn main() void = {
	const a = rt::arg();
	const arg = *(&a: *[]u8);
	let secs: u64 = 0;
	if (lib::number(arg, &secs) == 0) {
		rt::println("usage: sleep <seconds>");
		rt::exit_with(1);
	};
	_ = posix::sleep_ms(secs * 1000);
};
