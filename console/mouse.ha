use architecture;

// PS/2 mouse on the i8042 auxiliary port. Polled from input paths, not IRQ12.

let mouse_ready = false;
let mouse_got = 0z;
let mouse_packet: [4]u8 = [0...];
let packet_len = 3z;
let turned = 0;
let mouse_accx = 0;
let mouse_accy = 0;
let mouse_btns: u8 = 0;
// Reporting starts on the first /dev/mouse read. Packets sent before that
// would sit in the controller output buffer and block keyboard bytes.
let reporting = false;

fn wait_write() void = {
	for (let i = 0; i < 100000 && (architecture::inb(0x64) & 2) != 0; i += 1) {
		architecture::pause();
	};
};

fn wait_read() void = {
	for (let i = 0; i < 100000 && (architecture::inb(0x64) & 1) == 0; i += 1) {
		architecture::pause();
	};
};

fn flush() void = {
	for (let i = 0; i < 64 && (architecture::inb(0x64) & 1) != 0; i += 1) {
		_ = architecture::inb(0x60);
	};
};

fn aux_write(v: u8) void = {
	wait_write();
	architecture::outb(0x64, 0xD4);
	wait_write();
	architecture::outb(0x60, v);
};

fn aux_reply() u8 = {
	wait_read();
	return architecture::inb(0x60);
};

const KNOCK: [3]u8 = [200, 100, 80];

export fn mouse_init() void = {
	flush();
	wait_write();
	architecture::outb(0x64, 0xA8);		// enable the auxiliary device
	wait_write();
	architecture::outb(0x64, 0x20);		// read the controller config
	const cfg = aux_reply();
	const ncfg = (cfg | 0x02) & ~(0x20: u8);	// IRQ12 on, clock on
	wait_write();
	architecture::outb(0x64, 0x60);		// write the config back
	wait_write();
	architecture::outb(0x60, ncfg);
	aux_write(0xF6);		// set defaults
	_ = aux_reply();
	aux_write(0xF5);		// data reporting off until /dev/mouse is read
	_ = aux_reply();
	for (let i = 0z; i < len(KNOCK); i += 1) {
		aux_write(0xF3);
		_ = aux_reply();
		aux_write(KNOCK[i]);
		_ = aux_reply();
	};
	aux_write(0xF2);
	_ = aux_reply();
	packet_len = if (aux_reply() == 3) 4 else 3;
	mouse_got = 0;
	mouse_ready = true;
};

fn mouse_pending() bool = {
	if (!mouse_ready) {
		return false;
	};
	const st = architecture::inb(0x64);
	return (st & 1) != 0 && (st & 0x20) != 0;
};

// Interrupts stay off through a packet: another input thread could otherwise
// take the remaining bytes and resynchronise on a data byte.
export fn mouse_poll() void = {
	const irq = architecture::irq_save();
	for (mouse_pending()) {
		const b = architecture::inb(0x60);
		if (mouse_got == 0 && (b & 0x08) == 0) {
			continue;	// a stale byte; wait for a packet head
		};
		mouse_packet[mouse_got] = b;
		mouse_got += 1;
		if (mouse_got == packet_len) {
			mouse_got = 0;
			const flags = mouse_packet[0];
			if ((flags & 0xC0) != 0) {
				continue;
			};
			let dx = mouse_packet[1]: int;
			let dy = mouse_packet[2]: int;
			if ((flags & 0x10) != 0) {
				dx -= 256;
			};
			if ((flags & 0x20) != 0) {
				dy -= 256;
			};
			mouse_accx += dx;
			mouse_accy -= dy;	// screen y grows downward
			if (packet_len == 4) {
				turned += mouse_packet[3]: i8: int;
			};
			if (mouse_btns != (flags & 0x07)) {
				mouse_btns = flags & 0x07;
				break;
			};
		};
	};
	architecture::irq_restore(irq);
};

export fn mouse_dx() int = {
	const irq = architecture::irq_save();
	const v = mouse_accx;
	mouse_accx = 0;
	architecture::irq_restore(irq);
	return v;
};

export fn mouse_dy() int = {
	const irq = architecture::irq_save();
	const v = mouse_accy;
	mouse_accy = 0;
	architecture::irq_restore(irq);
	return v;
};

export fn mouse_turn() int = {
	const irq = architecture::irq_save();
	const v = turned;
	turned = 0;
	architecture::irq_restore(irq);
	return v;
};

export fn mouse_buttons() u8 = mouse_btns;

export fn mouse_reporting_on() bool = return reporting;

// Turn packet reporting on, once. Called when /dev/mouse is read.
export fn mouse_enable() void = {
	if (reporting || !mouse_ready) {
		return;
	};
	aux_write(0xF4);		// enable data reporting
	_ = aux_reply();
	reporting = true;
};

// Drain pending packets and throw them away. The keyboard path uses this
// for stray bytes while reporting is off, so they never block a key byte.
export fn mouse_discard() void = {
	for (mouse_pending()) {
		mouse_poll();
	};
	const irq = architecture::irq_save();
	mouse_accx = 0;
	mouse_accy = 0;
	turned = 0;
	architecture::irq_restore(irq);
};

// /dev/mouse events are 64-bit words: signed dx and dy in the low halves,
// button bits at byte 4. Buttons are the current state, not edges; movement
// folds into the pending word.

def MEVQ: size = 64;
let mq_dx: [MEVQ]int = [0...];
let mq_dy: [MEVQ]int = [0...];
let mq_b: [MEVQ]u8 = [0...];
let mhead = 0z;
let mn = 0z;

export fn mouse_note(dx: int, dy: int, b: u8) void = {
	const irq = architecture::irq_save();
	if (mn > 0) {
		const t = (mhead + mn - 1) % MEVQ;
		if (mq_b[t] == b && (dx != 0 || dy != 0)) {
			let x = mq_dx[t] + dx;
			let y = mq_dy[t] + dy;
			// Clamp to the 16 bits a word holds.
			if (x > 32767) {
				x = 32767;
			};
			if (x < -32768) {
				x = -32768;
			};
			if (y > 32767) {
				y = 32767;
			};
			if (y < -32768) {
				y = -32768;
			};
			mq_dx[t] = x;
			mq_dy[t] = y;
			architecture::irq_restore(irq);
			return;
		};
	};
	if (mn == MEVQ) {
		// Drop the oldest word; keep the current button state.
		mhead = (mhead + 1) % MEVQ;
		mn -= 1;
	};
	const t = (mhead + mn) % MEVQ;
	mq_dx[t] = dx;
	mq_dy[t] = dy;
	mq_b[t] = b;
	mn += 1;
	architecture::irq_restore(irq);
};

export fn mouseev(out: *u64) bool = {
	const irq = architecture::irq_save();
	if (mn == 0) {
		architecture::irq_restore(irq);
		return false;
	};
	const i = mhead;
	*out = ((mq_dx[i]: u64) & 0xFFFF)
		| (((mq_dy[i]: u64) & 0xFFFF) << 16)
		| (((mq_b[i]: u64) & 0xFF) << 32);
	mhead = (mhead + 1) % MEVQ;
	mn -= 1;
	architecture::irq_restore(irq);
	return true;
};
