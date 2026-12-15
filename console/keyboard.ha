use architecture;
use block;
use sched;

const unshifted: [128]u8 = [
	0,    0x1B, '1',  '2',  '3',  '4',  '5',  '6',
	'7',  '8',  '9',  '0',  '-',  '=',  '\b', '\t',
	'q',  'w',  'e',  'r',  't',  'y',  'u',  'i',
	'o',  'p',  '[',  ']',  '\n', 0,    'a',  's',
	'd',  'f',  'g',  'h',  'j',  'k',  'l',  ';',
	'\'', '`',  0,    '\\', 'z',  'x',  'c',  'v',
	'b',  'n',  'm',  ',',  '.',  '/',  0,    '*',
	0,    ' ',  0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
];

const shifted: [128]u8 = [
	0,    0x1B, '!',  '@',  '#',  '$',  '%',  '^',
	'&',  '*',  '(',  ')',  '_',  '+',  '\b', '\t',
	'Q',  'W',  'E',  'R',  'T',  'Y',  'U',  'I',
	'O',  'P',  '{',  '}',  '\n', 0,    'A',  'S',
	'D',  'F',  'G',  'H',  'J',  'K',  'L',  ':',
	'"',  '~',  0,    '|',  'Z',  'X',  'C',  'V',
	'B',  'N',  'M',  '<',  '>',  '?',  0,    '*',
	0,    ' ',  0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
	0,    0,    0,    0,    0,    0,    0,    0,
];

let shift = false;
let ctrl = false;
let alt = false;

// E0-prefixed set 1 codes; release sets bit 7.

// Pending bytes of an escape sequence for an extended key.
def SEQ: size = 24;
let q: [SEQ]u8 = [0...];
let qhead: size = 0;
let qtail: size = 0;
let qn: size = 0;
// Owner of the keyboard when the scancode arrived; file input to that thread.
let keyowner: size = 0;
// Set by the E0 that prefixes the second scancode of an extended key.
let ext = false;

fn qput(b: u8) void = {
	// File against the owner before the ring can drop anything.
	sched::queue_input_to(keyowner, b);
	if (qn == SEQ) {
		return;
	};
	q[qtail] = b;
	qtail = (qtail + 1) % SEQ;
	qn += 1;
};

// CSI <final>, as the arrow keys use.
fn csi(final: int) void = {
	qput(0x1B);
	qput(0x5B);
	qput(final: u8);
};

// Send the digit as a character; a raw byte would be read as a control code.
fn csi_tilde(digit: int) void = {
	qput(0x1B);
	qput(0x5B);
	qput(('0': u8) + (digit: u8));
	qput(0x7E);
};

// IRQ1 drains the controller's single byte before the next key can overwrite it.
def RAW: size = 64;
let raw: [RAW]u8 = [0...];
let rawhead: size = 0;
let rawtail: size = 0;
let rawn: size = 0;

fn take_hw() u8 = {
	let st = architecture::inb(0x64);
	if ((st & 1) == 0) {
		return 0;
	};
	if ((st & 0x20) != 0) {
		// A mouse byte is at the head of the output buffer. While nobody
		// reads /dev/mouse the packets are drained and discarded, so a
		// key byte behind them is never starved.
		if (mouse_reporting_on()) {
			return 0;
		};
		mouse_discard();
		st = architecture::inb(0x64);
		if ((st & 1) == 0 || (st & 0x20) != 0) {
			return 0;
		};
	};
	return architecture::inb(0x60);
};

let took_hw = false;

fn take() u8 = {
	if (rawn > 0) {
		const sc = raw[rawhead];
		rawhead = (rawhead + 1) % RAW;
		rawn -= 1;
		took_hw = false;
		return sc;
	};
	keyowner = sched::focus_thread();
	took_hw = true;
	return take_hw();
};

fn kb_wait_write() void = {
	for (let i = 0; i < 100000; i += 1) {
		if ((architecture::inb(0x64) & 2) == 0) {
			return;
		};
	};
};

fn kb_wait_read() void = {
	for (let i = 0; i < 100000; i += 1) {
		if ((architecture::inb(0x64) & 1) != 0) {
			return;
		};
	};
};

export fn keyboard_init() void = {
	kb_wait_write();
	architecture::outb(0x64, 0xAE);			// enable the keyboard port
	// Drop stale bytes held by the controller.
	for (let i = 0; i < 16; i += 1) {
		if ((architecture::inb(0x64) & 1) == 0) {
			break;
		};
		_ = architecture::inb(0x60);
	};
	kb_wait_write();
	architecture::outb(0x64, 0x20);			// ask for the configuration byte
	kb_wait_read();
	const cfg = architecture::inb(0x60);
	// Bit 0 enables IRQ1; without it the ring never fills.
	kb_wait_write();
	architecture::outb(0x64, 0x60);			// this is the configuration byte
	kb_wait_write();
	architecture::outb(0x60, cfg | 1);
	// Select set 1; the tables below assume it.
	kb_send(0xF0);
	kb_send(0x01);
};

fn kb_send(v: u8) void = {
	kb_wait_write();
	// 0xD2 writes to the keyboard; 0xD4 would hit the mouse.
	architecture::outb(0x64, 0xD2);
	kb_wait_write();
	architecture::outb(0x60, v);
	for (let i = 0; i < 100000; i += 1) {
		if ((architecture::inb(0x64) & 1) != 0) {
			_ = architecture::inb(0x60);	// the acknowledgement
			break;
		};
	};
};

export fn keyboard_irq() void = {
	const sc = take_hw();
	if (sc == 0) {
		return;
	};
	ingest(sc);
};

fn ingest(sc: u8) void = {
	if (rawn == RAW) {
		// Drop the oldest; the controller would drop the newest.
		rawhead = (rawhead + 1) % RAW;
		rawn -= 1;
	};
	raw[rawtail] = sc;
	rawtail = (rawtail + 1) % RAW;
	rawn += 1;
	// Remember the owner now, before a later reader turns the code into text.
	keyowner = sched::focus_thread();
	note_event(sc);
	feed(sc);
};

export fn keyboard_has_data() bool = {
	if (qn > 0 || rawn > 0) {
		return true;
	};
	// Poll the controller when the IRQ has not filled the ring. A stray
	// mouse byte at the head is drained first (see take_hw).
	let st = architecture::inb(0x64);
	if ((st & 1) != 0 && (st & 0x20) != 0 && !mouse_reporting_on()) {
		mouse_discard();
		st = architecture::inb(0x64);
	};
	return (st & 1) != 0 && (st & 0x20) == 0;
};

fn feed(sc: u8) void = {
	if (sc == 0x2A || sc == 0x36) {
		shift = true;
		return;
	};
	if (sc == 0xAA || sc == 0xB6) {
		shift = false;
		return;
	};
	// Ctrl: 1D, or E0 1D on the right. Alt: 38, or E0 38.
	if (sc == 0x1D) {
		ctrl = true;
		return;
	};
	if (sc == 0x9D) {
		ctrl = false;
		return;
	};
	if (sc == 0x38) {
		alt = true;
		return;
	};
	if (sc == 0xB8) {
		alt = false;
		return;
	};
	if (sc == 0xE0) {
		ext = true;
		return;
	};
	const was_ext = ext;
	ext = false;
	if (was_ext) {
		if (sc == 0x48) {
			csi(0x41);                 // Up
		} else if (sc == 0x50) {
			csi(0x42);                 // Down
		} else if (sc == 0x4D) {
			csi(0x43);                 // Right
		} else if (sc == 0x4B) {
			csi(0x44);                 // Left
		} else if (sc == 0x47) {
			csi_tilde(1);              // Home
		} else if (sc == 0x49) {
			csi_tilde(5);              // Page Up
		} else if (sc == 0x4F) {
			csi_tilde(4);              // End
		} else if (sc == 0x51) {
			csi_tilde(6);              // Page Down
		} else if (sc == 0x52) {
			csi_tilde(2);              // Insert
		} else if (sc == 0x53) {
			if (ctrl && alt) {
				_ = block::flush();
				architecture::reboot();
			};
			csi_tilde(3);              // Delete
		} else if (sc == 0x1D) {
			ctrl = true;               // E0 1D is the right Ctrl
		} else if (sc == 0x9D) {
			ctrl = false;
		} else if (sc == 0x38) {
			alt = true;                // E0 38 is the right Alt
		} else if (sc == 0xB8) {
			alt = false;
		} else if (sc == 0x5B) {
			csi_tilde(1);              // keypad Home
		} else if (sc == 0x5C) {
			csi_tilde(4);              // keypad End
		};
		return;
	};
	if ((sc & 0x80) != 0) {
		return;
	};
	const ch = if (shift) shifted[sc: size] else unshifted[sc: size];
	// Ctrl-letter: Ctrl-C is 3, Ctrl-S is 19, Ctrl-X is 24.
	if (ctrl && ch >= ('a': u8) && ch <= ('z': u8)) {
		qput(ch & 0x1F);
		return;
	};
	if (ctrl && ch >= ('A': u8) && ch <= ('Z': u8)) {
		qput(ch & 0x1F);
		return;
	};
	qput(ch);
};

export fn keyboard_getc() u8 = {
	// Drain queued bytes first so an escape sequence is not split.
	for (true) {
		if (qn > 0) {
			const b = q[qhead];
			qn -= 1;
			qhead = (qhead + 1) % SEQ;
			return b;
		};
		const sc = take();
		if (sc == 0) {
			return 0;
		};
		// Ring scancodes are already translated.
		if (took_hw) {
			feed(sc);
		};
	};
};

// /dev/kbd events: scancode in the low byte, KEY_UP in bit 8, KEY_EXT in bit 9.
export def KEY_UP: u64 = 0x100;
export def KEY_EXT: u64 = 0x200;

def KEV: size = 64;
let kev: [KEV]u64 = [0...];
let kevhead: size = 0;
let kevtail: size = 0;
let kevn: size = 0;
// Separate E0 flag: the two queues are drained at different times.
let kevext = false;
let pauseleft: u8 = 0;

fn kevput(e: u64) void = {
	if (kevn == KEV) {
		// Drop the oldest edge; the controller would drop the newest.
		kevhead = (kevhead + 1) % KEV;
		kevn -= 1;
	};
	kev[kevtail] = e;
	kevtail = (kevtail + 1) % KEV;
	kevn += 1;
};

fn note_event(sc: u8) void = {
	if (pauseleft > 0) {
		// Pause is six bytes (E1 ...); later bytes are not phantom keys.
		pauseleft -= 1;
		kevext = false;
		return;
	};
	if (sc == 0xE0) {
		kevext = true;
		return;
	};
	if (sc == 0xE1) {
		pauseleft = 5;
		kevext = false;
		return;
	};
	const ext = kevext;
	kevext = false;
	const code = (sc & 0x7F): u64;
	const up: u64 = if ((sc & 0x80) != 0) KEY_UP else 0;
	const x: u64 = if (ext) KEY_EXT else 0;
	kevput(code | up | x);
};

export fn keyboard_keyev() u64 = {
	// Drain the controller first: an edge since the last IRQ would wait.
	for (true) {
		const sc = take_hw();
		if (sc == 0) {
			break;
		};
		ingest(sc);
	};
	if (kevn == 0) {
		return 0;
	};
	const e = kev[kevhead];
	kevhead = (kevhead + 1) % KEV;
	kevn -= 1;
	return e;
};
