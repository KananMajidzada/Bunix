use architecture;

// Primary IDE controller in PIO mode on the conventional ports.

def DATA: u16 = 0x1F0;
def SECT: u16 = 0x1F2;
def LBA0: u16 = 0x1F3;
def LBA1: u16 = 0x1F4;
def LBA2: u16 = 0x1F5;
def DRVS: u16 = 0x1F6;
def CMDS: u16 = 0x1F7;
def STAT: u16 = 0x1F7;

def BSY: u8 = 0x80;
// ATA status bit 3 is data ready. Bit 6 is RDY, which stays set long before a
// command has put data in the buffer; waiting on it lets a real drive be read
// too early.
def DRQ: u8 = 0x08;
def ERR: u8 = 0x01;
def DF: u8 = 0x20;
def LSIZE: u64 = 512;

let present: bool = false;
let nsec: u64 = 0;
let ident: [512]u8 = [0...];
let modelbuf: [40]u8 = [0...];
let modellen: size = 0;
let removable = false;
// 0: no table, 1: MBR, 2: GPT.
let table: u8 = 0;

@init fn init() void = {
	// The machine checks the permission for input and output against the
	// task state segment, and there is none until it is set up.
	architecture::tss_init();
	architecture::outb(DRVS, 0xA0);
	architecture::io_wait();
	if (architecture::inb(CMDS) == 0xFF) {
		return;
	};
	architecture::outb(CMDS, 0xEC);
	architecture::io_wait();
	if (architecture::inb(CMDS) == 0x00) {
		return;
	};
	if (!wait_bsy() || !wait_drq()) {
		return;
	};
	architecture::insl(DATA, (&ident[0]: uintptr), 128);
	const w60 = (ident[120]: u32) | ((ident[121]: u32) << 8);
	const w61 = (ident[122]: u32) | ((ident[123]: u32) << 8);
	nsec = (w61: u64 << 16) | (w60: u64);
	_ = wait_bsy();
	present = nsec > 0;
	if (!present) {
		return;
	};
	removable = (ident[0] & 0x80) != 0;
	for (let i = 0z; i < 20; i += 1) {
		const hi = ident[54 + (i * 2) + 1];
		const lo = ident[54 + (i * 2)];
		if (hi < 0x20 || hi > 0x7E || lo < 0x20 || lo > 0x7E) {
			break;
		};
		modelbuf[modellen] = hi;
		modellen += 1;
		modelbuf[modellen] = lo;
		modellen += 1;
	};
	for (modellen > 0 && modelbuf[modellen - 1] == (' ': u8)) {
		modellen -= 1;
	};
	detect_table();
};

fn detect_table() void = {
	let buf: [512]u8 = [0...];
	if (read(1, buf[..])) {
		const sig: [8]u8 = ['E': u8, 'F': u8, 'I': u8, ' ': u8,
			'P': u8, 'A': u8, 'R': u8, 'T': u8];
		let same = true;
		for (let i = 0z; i < 8; i += 1) {
			if (buf[i] != sig[i]) {
				same = false;
			};
		};
		if (same) {
			table = 2;
			return;
		};
	};
	if (read(0, buf[..]) && buf[510] == 0x55 && buf[511] == 0xAA) {
		table = 1;
	};
};

export fn present_drive() bool = present;
export fn nsect() u64 = nsec;
export fn model() str = {
	if (modellen == 0) {
		return "unknown disk";
	};
	return *(&modelbuf[..modellen]: *str);
};
export fn is_removable() bool = removable;
export fn table_name() str = {
	if (table == 2) {
		return "gpt";
	};
	if (table == 1) {
		return "mbr";
	};
	return "none";
};

fn wait_bsy() bool = {
	for (let i = 0z; i < 1000000; i += 1) {
		const st = architecture::inb(STAT);
		if ((st & (ERR | DF)) != 0) {
			return false;
		};
		if ((st & BSY) == 0) {
			return true;
		};
	};
	return false;
};

fn wait_drq() bool = {
	for (let i = 0z; i < 1000000; i += 1) {
		const st = architecture::inb(STAT);
		if ((st & (ERR | DF)) != 0) {
			return false;
		};
		if ((st & DRQ) != 0) {
			return true;
		};
	};
	return false;
};

fn select(sec: u64, cmd: u8) bool = {
	if (!present || sec >= nsec) {
		return false;
	};
	architecture::outb(DRVS, 0xE0 | ((sec >> 24) & 0x0F): u8);
	architecture::io_wait();
	architecture::outb(SECT, 1);
	architecture::outb(LBA0, sec: u8);
	architecture::outb(LBA1, (sec >> 8): u8);
	architecture::outb(LBA2, (sec >> 16): u8);
	architecture::outb(CMDS, cmd);
	// The drive needs 400 ns after the select and after the command before
	// its status can be trusted.
	architecture::io_wait();
	return true;
};

export fn read(sec: u64, buf: []u8) bool = {
	if (len(buf) < LSIZE: size || !select(sec, 0x20)) {
		return false;
	};
	if (!wait_bsy() || !wait_drq()) {
		return false;
	};
	architecture::insl(DATA, (&buf[0]: uintptr), 128);
	return true;
};

export fn write(sec: u64, buf: []u8) bool = {
	if (len(buf) < LSIZE: size || !select(sec, 0x30)) {
		return false;
	};
	if (!wait_bsy() || !wait_drq()) {
		return false;
	};
	architecture::outsl(DATA, (&buf[0]: uintptr), 128);
	if (!wait_bsy()) {
		return false;
	};
	return (architecture::inb(STAT) & ERR) == 0;
};