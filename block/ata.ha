use architecture;


def DATA: u16 = 0x1F0;
def SECT: u16 = 0x1F2;
def LBA0: u16 = 0x1F3;
def LBA1: u16 = 0x1F4;
def LBA2: u16 = 0x1F5;
def DRVS: u16 = 0x1F6;
def CMDS: u16 = 0x1F7;
def STAT: u16 = 0x1F7;

def BSY: u8 = 0x80;
// Wait on DRQ (bit 3), not RDY (bit 6): RDY is set before data is available.
def DRQ: u8 = 0x08;
def ERR: u8 = 0x01;
def DF: u8 = 0x20;
def LSIZE: u64 = 512;
def RETRIES: size = 4;
def CACHE_FLUSH: u8 = 0xE7;

let present: bool = false;
let nsec: u64 = 0;
let ident: [512]u8 = [0...];
let modelbuf: [40]u8 = [0...];
let modellen: size = 0;
let removable = false;
let table: u8 = 0;
let last_lba: u64 = 0;
let last_status: u8 = 0;
let last_err: u8 = 0;

@init fn init() void = {
	// I/O permission comes from the TSS.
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
	if (nsec > 1 && read(1, buf[..])) {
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
			last_status = st;
			last_err = architecture::inb(0x1F1);
			return false;
		};
		if ((st & BSY) == 0) {
			return true;
		};
	};
	last_status = architecture::inb(STAT);
	last_err = architecture::inb(0x1F1);
	return false;
};

fn wait_drq() bool = {
	for (let i = 0z; i < 1000000; i += 1) {
		const st = architecture::inb(STAT);
		if ((st & (ERR | DF)) != 0) {
			last_status = st;
			last_err = architecture::inb(0x1F1);
			return false;
		};
		if ((st & DRQ) != 0) {
			return true;
		};
	};
	last_status = architecture::inb(STAT);
	last_err = architecture::inb(0x1F1);
	return false;
};

fn select(sec: u64, cmd: u8) bool = {
	if (!present || sec >= nsec) {
		return false;
	};
	// The last command may still be finishing on real disks.
	if (!wait_bsy()) {
		return false;
	};
	architecture::outb(DRVS, 0xE0 | ((sec >> 24) & 0x0F): u8);
	architecture::io_wait();
	architecture::outb(SECT, 1);
	architecture::outb(LBA0, sec: u8);
	architecture::outb(LBA1, (sec >> 8): u8);
	architecture::outb(LBA2, (sec >> 16): u8);
	architecture::outb(CMDS, cmd);
	// 400 ns after select and after command before reading status.
	architecture::io_wait();
	return true;
};

fn soft_reset() void = {
	// SRST on the device control register, then clear it.
	architecture::outb(0x3F6, 0x06);
	architecture::io_wait();
	architecture::outb(0x3F6, 0x02);
	for (let i = 0z; i < 16; i += 1) {
		architecture::io_wait();
	};
	_ = wait_bsy();
	architecture::outb(DRVS, 0xE0);
	architecture::io_wait();
	_ = wait_bsy();
};

fn read_once(sec: u64, buf: []u8) bool = {
	if (len(buf) < LSIZE: size || !select(sec, 0x20)) {
		return false;
	};
	if (!wait_bsy() || !wait_drq()) {
		return false;
	};
	architecture::insl(DATA, (&buf[0]: uintptr), 128);
	if (!wait_bsy()) {
		return false;
	};
	last_status = architecture::inb(STAT);
	if ((last_status & (ERR | DF)) != 0) {
		last_err = architecture::inb(0x1F1);
		return false;
	};
	last_err = 0;
	return true;
};

export fn read(sec: u64, buf: []u8) bool = {
	last_lba = sec;
	for (let i = 0z; i < RETRIES; i += 1) {
		if (read_once(sec, buf)) {
			return true;
		};
		soft_reset();
	};
	return false;
};

fn write_once(sec: u64, buf: []u8) bool = {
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
	last_status = architecture::inb(STAT);
	if ((last_status & (ERR | DF)) != 0) {
		last_err = architecture::inb(0x1F1);
		return false;
	};
	last_err = 0;
	return true;
};

export fn flush() bool = {
	if (!present) {
		return true;
	};
	if (!wait_bsy()) {
		return false;
	};
	architecture::outb(DRVS, 0xE0);
	architecture::io_wait();
	architecture::outb(CMDS, CACHE_FLUSH);
	architecture::io_wait();
	if (!wait_bsy()) {
		return false;
	};
	last_status = architecture::inb(STAT);
	if ((last_status & (ERR | DF)) != 0) {
		last_err = architecture::inb(0x1F1);
		return false;
	};
	last_err = 0;
	return true;
};

export fn write(sec: u64, buf: []u8) bool = {
	last_lba = sec;
	for (let i = 0z; i < RETRIES; i += 1) {
		if (write_once(sec, buf)) {
			return true;
		};
		soft_reset();
	};
	return false;
};

export fn last() u64 = last_lba;
export fn last_stat() u8 = last_status;
export fn last_error() u8 = last_err;