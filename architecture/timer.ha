def HZ: u32 = 100;

let tick: u64 = 0;

// Set by the timer interrupt, taken by the syscall path: the network is
// polled there, in thread context, never inside the interrupt itself.
let net_due = false;

export fn timer_init() void = {
	const divisor = 1193182 / HZ;
	outb(0x43, 0x36);			// channel 0, mode 3, binary
	outb(0x40, (divisor & 0xFF): u8);
	outb(0x40, ((divisor >> 8) & 0xFF): u8);
};

export fn timer_tick() void = {
	tick += 1;
	net_due = true;
};

export fn net_due_take() bool = {
	const d = net_due;
	net_due = false;
	return d;
};

export fn ticks() u64 = tick;

export fn seconds() u64 = tick / HZ;

export fn millis() u64 = {
	return tick * (1000 / (HZ: u64));
};
