use architecture;

def COM1: u16 = 0x3F8;

// A machine need not have COM1. Writing to a missing UART is harmless, but
// waiting for its transmit-ready bit forever is not, so the scratch register
// is used to decide whether there is a real 16550 there at all.
let present: bool = false;

// Bring up COM1 at 115200 baud, 8N1, with the FIFOs enabled.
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
	// There is no timeout here on purpose: with a real UART the line drains,
	// and a bounded loop would throw bytes away when the other end is slow.
	// A missing UART is handled by the presence probe in serial_init.
	for ((architecture::inb(COM1 + 5) & 0x20) == 0) void;
	architecture::outb(COM1, ch);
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
