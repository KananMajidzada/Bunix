use architecture;
use fb;
use rt;
use sound;

// Kernel faults stop here; bad user addresses kill the program instead.
// Interrupts are off and the stack may be bad: no allocation, only the shadow
// framebuffer mapped at boot.

def WHITE: u32 = 0xFFFFFF;
def BLACK: u32 = 0x000000;
def X: size = 24;
def STEP: size = 20;

let heading: str = "Fault";
let why: str = "kernel fault";

export fn describe(what: str, reason: str) void = {
	heading = what;
	why = reason;
};

// Use serial directly: the console would draw over the panic picture.
fn say(s: str) void = {
	const b = *(&s: *[]u8);
	for (let i = 0z; i < len(b); i += 1) {
		architecture::outb(0x3F8, b[i]);
	};
	architecture::outb(0x3F8, ('\n': u8));
};

fn copy(buf: []u8, s: str) size = {
	const b = *(&s: *[]u8);
	let n = 0z;
	for (let i = 0z; i < len(b) && n < len(buf); i += 1) {
		buf[n] = b[i];
		n += 1;
	};
	return n;
};

fn hex(buf: []u8, v: u64) size = {
	let n = 0z;
	for (let i = 0z; i < 16; i += 1) {
		const shift = ((15 - i) * 4): u64;
		const d = ((v >> shift) & 0xF): u8;
		buf[n] = if (d < 10) ('0': u8) + d else ('a': u8) + (d - 10);
		n += 1;
	};
	return n;
};

let y: size = X;

fn row(s: str) void = {
	if (fb::active()) {
		fb::text(X, y, s, BLACK, WHITE);
	};
	y += STEP;
	say(s);
};

fn valued(label: str, v: u64) void = {
	let buf: [80]u8 = [0...];
	let n = copy(buf[..], label);
	for (n < 10) {
		buf[n] = (' ': u8);
		n += 1;
	};
	buf[n] = ('0': u8);
	buf[n + 1] = ('x': u8);
	n += 2;
	n += hex(buf[n..], v);
	row(*(&buf[..n]: *str));
};

fn show(title: str, reason: str, regs: nullable *architecture::registers) never = {
	// Interrupts and scheduler stay off while printing.
	architecture::cli();
	sound::audio_stop();

	if (fb::active()) {
		fb::fill(0, 0, fb::width(), fb::height(), WHITE);
	};

	y = X;
	say("");
	row(title);
	row("");

	let line: [160]u8 = [0...];
	let n = copy(line[..], "reason: ");
	n += copy(line[n..], reason);
	row(*(&line[..n]: *str));
	row("The kernel stopped. Reboot to start again.");
	row("");

	match (regs) {
	case null => void;
	case let f: *architecture::registers =>
		valued("vector", f.vector);
		valued("error", f.error);
		valued("cs", f.cs);
		valued("rflags", f.rflags);
		row("");
		valued("rip", f.rip);
		valued("rsp", f.rsp);
		valued("rbp", f.rbp);
		valued("rax", f.rax);
		valued("rbx", f.rbx);
		valued("rcx", f.rcx);
		valued("rdx", f.rdx);
		valued("rsi", f.rsi);
		valued("rdi", f.rdi);
		valued("r8", f.r8);
		valued("r9", f.r9);
		valued("r10", f.r10);
		valued("r11", f.r11);
		valued("r12", f.r12);
		valued("r13", f.r13);
		valued("r14", f.r14);
		valued("r15", f.r15);
		valued("cr2", architecture::fault_address());
		row("");
	};
	row("No process is running. Turn the machine off, or reset it.");

	if (fb::active()) {
		fb::present();
	};
	rt::halt();
};

export fn fault(regs: *architecture::registers) never = {
	show(heading, why, regs);
};

export fn panic(reason: str) never = {
	show("Kernel Panic", reason, null);
};
