use architecture;

// SB16: 8- or 16-bit PCM through ISA DMA, one block at a time, IRQ on completion.
// IRQ and DMA channels are read from the card, not assumed.
// The DMA buffer must be in the first 16 MiB; audio.ha owns it.

def RESET: u16 = 0x06;
def MIX_ADDR: u16 = 0x04;
def MIX_DATA: u16 = 0x05;
def READ_DATA: u16 = 0x0A;
def WRITE_DATA: u16 = 0x0C;
def READ_STATUS: u16 = 0x0E;
def IRQ16_ACK: u16 = 0x0F;

def MIN_RATE: u32 = 5000;
def MAX_RATE: u32 = 45000;

let base: u16 = 0x220;
let found: bool = false;
let irqline: u8 = 5;
let dma_low: u8 = 1;
let dma_high: u8 = 5;
let version: u16 = 0;

export fn present() bool = found;
export fn irq() u8 = irqline;
export fn dma8() u8 = dma_low;
export fn dma16() u8 = dma_high;
export fn base_port() u16 = base;
export fn dsp_version() u16 = version;

fn wait_write() bool = {
	for (let i = 0u64; i < 100000; i += 1) {
		if ((architecture::inb(base + WRITE_DATA) & 0x80) == 0) {
			return true;
		};
	};
	return false;
};

fn wr(v: u8) bool = {
	if (!wait_write()) {
		return false;
	};
	architecture::outb(base + WRITE_DATA, v);
	return true;
};

fn rd(v: *u8) bool = {
	for (let i = 0u64; i < 100000; i += 1) {
		if ((architecture::inb(base + READ_STATUS) & 0x80) != 0) {
			*v = architecture::inb(base + READ_DATA);
			return true;
		};
	};
	return false;
};

fn mix_write(reg: u8, val: u8) void = {
	architecture::outb(base + MIX_ADDR, reg);
	architecture::io_wait();
	architecture::outb(base + MIX_DATA, val);
	architecture::io_wait();
};

fn mix_read(reg: u8) u8 = {
	architecture::outb(base + MIX_ADDR, reg);
	architecture::io_wait();
	return architecture::inb(base + MIX_DATA);
};

fn reset() bool = {
	architecture::outb(base + RESET, 1);
	for (let i = 0u64; i < 64; i += 1) {
		architecture::io_wait();
	};
	architecture::outb(base + RESET, 0);
	for (let i = 0u64; i < 100000; i += 1) {
		if ((architecture::inb(base + READ_STATUS) & 0x80) != 0) {
			return architecture::inb(base + READ_DATA) == 0xAA;
		};
	};
	return false;
};

// DSP returns the high version byte first.
fn read_version() u16 = {
	if (!wr(0xE1)) {
		return 0;
	};
	let hi = 0u8;
	let lo = 0u8;
	if (!rd(&hi) || !rd(&lo)) {
		return 0;
	};
	return (hi: u16 << 8) | lo: u16;
};

fn irq_of(magic: u8) u8 = {
	switch (magic) {
	case 1 =>
		return 2;
	case 2 =>
		return 5;
	case 4 =>
		return 7;
	case 8 =>
		return 10;
	case =>
		return 5;
	};
};

// Mixer 0x81 bits name channels by number (0,1,3 / 5,6,7); not packed.
fn channel_of(mask: u8, high: bool) u8 = {
	if (high) {
		if ((mask & 0x20) != 0) {
			return 5;
		};
		if ((mask & 0x40) != 0) {
			return 6;
		};
		if ((mask & 0x80) != 0) {
			return 7;
		};
		return 0xFF;
	};
	if ((mask & 0x01) != 0) {
		return 0;
	};
	if ((mask & 0x02) != 0) {
		return 1;
	};
	if ((mask & 0x08) != 0) {
		return 3;
	};
	return 0xFF;
};

fn probe(b: u16) bool = {
	base = b;
	if (!reset()) {
		return false;
	};
	version = read_version();
	// Read the mixer only after a reset proves the card is there.
	const magic = mix_read(0x80);
	irqline = irq_of(magic);
	const mix81 = mix_read(0x81);
	const low = channel_of(mix81, false);
	const high = channel_of(mix81, true);
	if (low < 4) {
		dma_low = low;
	};
	if (high >= 5 && high <= 7) {
		dma_high = high;
	};
	return true;
};

export fn init() bool = {
	const bases: [4]u16 = [0x220, 0x240, 0x260, 0x280];
	for (let i = 0z; i < len(bases); i += 1) {
		if (probe(bases[i])) {
			found = true;
			break;
		};
	};
	if (!found) {
		return false;
	};
	// Mixer stays at full; volume is applied in software.
	mix_write(0x22, 0xFF);
	mix_write(0x04, 0xFF);
	wr(0xD1);
	return true;
};

export fn stop() void = {
	if (!found) {
		return;
	};
	// Halt DMA and close the speaker; a program may stop mid-block.
	_ = wr(0xD0);
	_ = wr(0xD5);
	_ = wr(0xD3);
	dma_mask(dma_low, true);
	dma_mask(dma_high, true);
};

export fn ack() void = {
	if (!found) {
		return;
	};
	// Reading either ACK port clears the IRQ.
	_ = architecture::inb(base + READ_STATUS);
	_ = architecture::inb(base + IRQ16_ACK);
};

fn dma_mask(ch: u8, mask: bool) void = {
	if (ch < 4) {
		const v = if (mask) (0x04: u8) + ch else ch;
		architecture::outb(0x0A, v);
	} else {
		const v = if (mask) (0x04: u8) + (ch - 4) else (ch - 4);
		architecture::outb(0xD4, v);
	};
};

fn dma_flip(ch: u8) void = {
	if (ch < 4) {
		architecture::outb(0x0C, 0);
	} else {
		architecture::outb(0xD8, 0);
	};
};

// Mode 0x48: single transfer, memory to device, address incrementing.
fn dma_mode(ch: u8) void = {
	if (ch < 4) {
		architecture::outb(0x0B, 0x48 + ch);
	} else {
		architecture::outb(0xD6, 0x48 + (ch - 4));
	};
};

fn dma_page(ch: u8) u16 = {
	if (ch == 0) {
		return 0x87;
	} else if (ch == 1) {
		return 0x83;
	} else if (ch == 2) {
		return 0x81;
	} else if (ch == 3) {
		return 0x82;
	} else if (ch == 5) {
		return 0x8B;
	} else if (ch == 6) {
		return 0x89;
	};
	return 0x8A;
};

fn dma_addr(ch: u8) u16 = {
	if (ch == 0) {
		return 0x00;
	} else if (ch == 1) {
		return 0x02;
	} else if (ch == 2) {
		return 0x04;
	} else if (ch == 3) {
		return 0x06;
	} else if (ch == 5) {
		return 0xC4;
	} else if (ch == 6) {
		return 0xC8;
	};
	return 0xCC;
};

fn dma_count(ch: u8) u16 = {
	if (ch == 0) {
		return 0x01;
	} else if (ch == 1) {
		return 0x03;
	} else if (ch == 2) {
		return 0x05;
	} else if (ch == 3) {
		return 0x07;
	} else if (ch == 5) {
		return 0xC6;
	} else if (ch == 6) {
		return 0xCA;
	};
	return 0xCE;
};

fn bytes_per_frame(channels: u8, bits: u8) size = {
	let f = if (bits == 16) 2z else 1z;
	if (channels == 2) {
		f = f * 2;
	};
	return f;
};

fn program_dma(ch: u8, addr: uintptr, bytes: size, wide: bool) void = {
	dma_mask(ch, true);
	dma_flip(ch);
	dma_mode(ch);
	// 16-bit DMA counts words and shifts the address; the page stays in bytes.
	let a = addr;
	let n = bytes;
	if (wide) {
		a = a >> 1;
		n /= 2;
	};
	if (n == 0) {
		n = 1;
	};
	const count = n - 1;
	architecture::outb(dma_page(ch), ((addr >> 16) & 0xFF): u8);
	architecture::outb(dma_addr(ch), (a & 0xFF): u8);
	architecture::outb(dma_addr(ch), ((a >> 8) & 0xFF): u8);
	architecture::outb(dma_count(ch), (count & 0xFF): u8);
	architecture::outb(dma_count(ch), ((count >> 8) & 0xFF): u8);
	dma_mask(ch, false);
};

// Returns once started; the IRQ signals the end of the block.
export fn play(addr: uintptr, bytes: size, rate: u32, channels: u8, bits: u8) bool = {
	if (!found || bytes == 0) {
		return false;
	};
	let r = rate;
	if (r < MIN_RATE) {
		r = MIN_RATE;
	} else if (r > MAX_RATE) {
		r = MAX_RATE;
	};
	const wide = bits == 16;
	const frame = bytes_per_frame(channels, bits);
	let n = bytes;
	if (n % frame != 0) {
		n -= n % frame;
	};
	if (n == 0) {
		return false;
	};
	let frames = n / frame;
	if (frames > 65536) {
		frames = 65536;
	};
	const ch = if (wide) dma_high else dma_low;
	program_dma(ch, addr, frames * frame, wide);
	if (!wr(0x41)) {
		return false;
	};
	if (!wr(((r >> 8) & 0xFF): u8) || !wr((r & 0xFF): u8)) {
		return false;
	};
	// Speaker on before transfer; a muted card would play nothing.
	if (!wr(0xD1)) {
		return false;
	};
	// Type byte: bit 5 stereo, bit 4 signed (16-bit only).
	let kind = 0u8;
	if (wide) {
		kind |= 0x10;
	};
	if (channels == 2) {
		kind |= 0x20;
	};
	const cmd = if (wide) 0xB0u8 else 0xC0u8;
	if (!wr(cmd) || !wr(kind)) {
		return false;
	};
	const count = (frames - 1): u16;
	if (!wr((count & 0xFF): u8) || !wr(((count >> 8) & 0xFF): u8)) {
		return false;
	};
	return true;
};
