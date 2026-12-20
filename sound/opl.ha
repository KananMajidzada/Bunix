use architecture;

// OPL3 (YMF262) FM synthesis on a Sound Blaster 16. The FM chip sits at the
// card's base port: index at base/base+1 for the first register bank and
// base+2/base+3 for the second. Nothing here turns into sound by itself; a
// program programs the chip with register writes, the same way it writes PCM
// to /dev/audio.

// A short port delay: the OPL needs a few ISA cycles between index and data.
fn delay() void = {
	for (let i = 0; i < 8; i += 1) {
		architecture::inb(0x84);
	};
};

fn regwrite(bank: u8, reg: u8, val: u8) void = {
	if (!present()) {
		return;
	};
	let port = base_port();
	if (bank != 0) {
		port += 2;
	};
	architecture::outb(port, reg);
	delay();
	architecture::outb(port + 1, val);
	delay();
};

// Reset both halves, turn OPL3 mode on, and silence every operator so a
// program starts from a quiet, known chip.
let fm_found = false;

export fn opl_init() void = {
	if (!present()) {
		return;
	};
	// An emulated SB16 may provide PCM without FM. Timer 1 must
	// overflow after 80 us and set both status bits on a real OPL.
	regwrite(0, 4, 0x60);
	regwrite(0, 4, 0x80);
	const before = architecture::inb(base_port());
	regwrite(0, 2, 0xff);
	regwrite(0, 4, 0x21);
	for (let i = 0; i < 256; i += 1) { architecture::inb(base_port()); };
	const after = architecture::inb(base_port());
	regwrite(0, 4, 0x60);
	regwrite(0, 4, 0x80);
	fm_found = (before & 0xe0) == 0 && (after & 0xe0) == 0xc0;
	if (!fm_found) { return; };
	regwrite(0, 0x01, 0x20); // RESET
	regwrite(0, 0x08, 0x00); // CSW, no waveform select
	regwrite(1, 0x05, 0x01); // OPL3 enable
	// Attack, decay, sustain, release and waveform per operator.
	for (let reg = 0x40; reg <= 0x5F; reg += 1) {
		regwrite(0, reg: u8, 0);
	};
	for (let reg = 0x60; reg <= 0x7F; reg += 1) {
		regwrite(0, reg: u8, 0);
	};
	for (let reg = 0x80; reg <= 0x9F; reg += 1) {
		regwrite(0, reg: u8, 0);
	};
	for (let reg = 0xE0; reg <= 0xFF; reg += 1) {
		regwrite(0, reg: u8, 0);
	};
	// Channels 0-8: frequency, octave, key-on and feedback off.
	for (let reg = 0xA0; reg <= 0xBD; reg += 1) {
		regwrite(0, reg: u8, 0);
	};
};

export fn opl_present() bool = fm_found;

// Reading /dev/opl answers "1" when an OPL3 is available and "0" otherwise.
export fn opl_status(buf: []u8, off: u64, n: size) size = {
	_ = off;
	_ = n;
	if (len(buf) < 2) {
		return 0;
	};
	if (fm_found) {
		buf[0] = ('1': u8);
	} else {
		buf[0] = ('0': u8);
	};
	buf[1] = ('\n': u8);
	return 2;
};

// /dev/opl takes (bank, register, value) triples. Incomplete triples are
// ignored. A machine without a card accepts the writes silently, like the
// PCM files do.
export fn opl_write(data: []u8, off: u64) size = {
	_ = off;
	let used = 0z;
	for (used + 2 < len(data)) {
		regwrite(data[used], data[used + 1], data[used + 2]);
		used += 3;
	};
	return used;
};
