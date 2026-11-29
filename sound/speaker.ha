use architecture;

// PC speaker: a square wave from PIT channel 2 through port 0x61.
// One pitch at a time; the wait lets the scheduler run other threads.

// freq 0 is a rest of ms milliseconds.
export fn tone(freq: u64, ms: u64) void = {
	if (ms == 0) {
		return;
	};
	if (freq == 0) {
		silence();
		wait_ms(ms);
		return;
	};
	// PIT runs at 1193182 Hz; channel 2 takes the reload low byte first.
	let div = 1193182 / freq;
	if (div < 1) {
		div = 1;
	};
	if (div > 65535) {
		div = 65535;
	};
	architecture::outb(0x43, 0xB6);
	architecture::outb(0x42, (div & 0xFF): u8);
	architecture::outb(0x42, ((div >> 8) & 0xFF): u8);
	const gate = architecture::inb(0x61);
	architecture::outb(0x61, gate | 0x03);
	wait_ms(ms);
	silence();
};

fn silence() void = {
	architecture::outb(0x61, architecture::inb(0x61) & 0xFC);
};

// Re-enable interrupts: the clock needs them to tick during the wait.
fn wait_ms(ms: u64) void = {
	architecture::sti();
	const end = architecture::millis() + ms;
	for (architecture::millis() < end) void;
	architecture::cli();
};
