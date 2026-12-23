use architecture;
use session;
use sched;
use rt;

let lastbtn: u8 = 0;
let in_poll = false;
let serial_only = false;
let display_started = false;

export fn set_serial_only(only: bool) void = {
	serial_only = only;
};

export fn configure(only: bool) void = {
	serial_only = only;
	if (!only && !display_started) {
		vga_init();
		mouse_init();
		vga_use_framebuffer(true);
		display_started = true;
	};
};

export fn use_framebuffer(on: bool) void = {
	if (!serial_only && display_started) {
		vga_use_framebuffer(on);
	};
};

// Output goes to serial and to the compositor's terminal. The window manager
// draws changed cells; full repaints stay with it.
export fn putc(ch: u8) void = {
	serial_putc(ch);
	if (serial_only) {
		return;
	};
	vga_putc(ch);
	session::putc(ch, session::target());
};

export fn screen_rows() size = {
	return vga_rows();
};

export fn screen_cols() size = {
	return vga_cols();
};

export fn sync() void = {
	void;
};

// IRQ1: take the scancode now; polling later would lose keys.
export fn irq(vec: u64) void = {
	if (vec == 33) {
		keyboard_irq();
	};
};


export fn write(buf: []u8) size = {
	for (let i = 0z; i < len(buf); i += 1) {
		putc(buf[i]);
	};
	return len(buf);
};

export fn write_raw(addr: uintptr, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		putc(*((addr + (i: uintptr)): *u8));
	};
};

export fn print(s: str) void = {
	write(*(&s: *[]u8));
};

export fn println(s: str) void = {
	print(s);
	putc('\n': u8);
};

export fn clear() void = {
	if (serial_only) {
		print("\x1B[2J\x1B[H");
		return;
	};
	vga_clear();
};

const hexchars: [16]u8 = ['0', '1', '2', '3', '4', '5', '6', '7',
	'8', '9', 'a', 'b', 'c', 'd', 'e', 'f'];

export fn printhex(n: u64) void = {
	let buf: [16]u8 = [0...];
	let i = len(buf);
	if (n == 0) {
		i -= 1;
		buf[i] = '0': u8;
	} else {
		let v = n;
		for (v > 0) {
			i -= 1;
			buf[i] = hexchars[v % 16]: u8;
			v /= 16;
		};
	};
	for (let j = i; j < len(buf); j += 1) {
		putc(buf[j]);
	};
};

export fn printnum(n: u64) void = {
	let buf: [20]u8 = [0...];
	let i = len(buf);
	if (n == 0) {
		i -= 1;
		buf[i] = '0': u8;
	} else {
		for (n > 0) {
			i -= 1;
			buf[i] = ((n % 10): u8) + ('0': u8);
			n /= 10;
		};
	};
	write(buf[i..]);
};

export fn getch() u8 = {
	for (true) {
		if (serial_has_data()) {
			return serial_getc();
		};
		if (serial_only) {
			architecture::pause();
			continue;
		};
		if (keyboard_has_data()) {
			const ch = keyboard_getc();
			if (ch != 0) {
				return ch;
			};
		};
		architecture::pause();
	};
};

// in_poll keeps two waiting threads from interleaving mouse packets.
export fn poll_mouse() void = {
	if (serial_only) {
		return;
	};
	mouse_enable();
	const irq = architecture::irq_save();
	if (in_poll) {
		architecture::irq_restore(irq);
		return;
	};
	in_poll = true;
	architecture::irq_restore(irq);
	mouse_poll();
	const dx = mouse_dx();
	const dy = mouse_dy();
	const b = mouse_buttons();
	// Queue pointer edges for /dev/mouse.
	if (dx != 0 || dy != 0 || b != lastbtn) {
		mouse_note(dx, dy, b);
		lastbtn = b;
	};
	let turn = mouse_turn();
	for (turn != 0) {
		mouse_note(0, 0, b | (if (turn < 0) 0x08u8 else 0x10u8));
		mouse_note(0, 0, b);
		turn += if (turn < 0) 1 else -1;
	};
	in_poll = false;
};

// Serial bytes are filed here; their owner is known only at this moment.
export fn pollch() u8 = {
	if (serial_has_data()) {
		const b = serial_getc();
		sched::queue_input_to(sched::focus_thread(), b);
		return b;
	};
	if (serial_only) {
		return 0;
	};
	if (keyboard_has_data()) {
		return keyboard_getc();
	};
	return 0;
};

export fn keyev() u64 = {
	return keyboard_keyev();
};

@init fn init() void = {
	// I/O permission comes from the TSS; set it up before enabling devices.
	architecture::tss_init();
	serial_init();
	// Display and pointer are set up in main after reading the command line.
	// IRQ1 needs the IDT and PIC ready first.
	rt::con_write = &write;
};
