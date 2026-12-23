use architecture;

def COM1: u16 = 0x3F8;

// Probe the scratch register: a missing UART can be written, but never reports
// transmit-ready.
let present: bool = false;
let depth: size = 1;
let space: size = 0;

export fn serial_init() void = {
	architecture::outb(COM1 + 3, 0x03);	// divisor latch off
	architecture::outb(COM1 + 7, 0xA5);
	present = architecture::inb(COM1 + 7) == 0xA5;
	if (!present) {
		return;
	};
	architecture::outb(COM1 + 1, 0x00);	// no interrupts
	architecture::outb(COM1 + 3, 0x80);	// divisor latch
	architecture::outb(COM1 + 0, 0x01);	// divisor low, 115200 baud
	architecture::outb(COM1 + 1, 0x00);	// divisor high
	architecture::outb(COM1 + 3, 0x03);	// 8 bits, no parity, one stop
	architecture::outb(COM1 + 2, 0x01);	// enable FIFOs, keep the receive queue
	if ((architecture::inb(COM1 + 2) & 0xC0) == 0xC0) {
		depth = 16;
	};
};

export fn serial_putc(ch: u8) void = {
	if (!present) {
		return;
	};
	if (ch == '\n': u8) {
		serial_out('\r': u8);
	};
	serial_out(ch);
};

fn serial_out(ch: u8) void = {
	// No timeout: a real UART drains, and a bound drops bytes on a slow peer.
	if (space == 0) {
		for ((architecture::inb(COM1 + 5) & 0x20) == 0) void;
		space = depth;
	};
	architecture::outb(COM1, ch);
	space -= 1;
};

export fn serial_has_data() bool = {
	return present && (architecture::inb(COM1 + 5) & 1) != 0;
};

export fn serial_getc() u8 = {
	if (!present) {
		return 0;
	};
	for (let i = 0z; i < 100000z; i += 1) {
		if ((architecture::inb(COM1 + 5) & 1) != 0) {
			return architecture::inb(COM1);
		};
	};
	return 0;
};
