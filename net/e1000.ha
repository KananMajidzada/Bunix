use architecture;
use mem;
use paging;

def E1000_VENDOR: u16 = 0x8086;
const e1000_ids: [_]u16 = [0x100E, 0x100F];

def R_CTRL: uintptr = 0x0000;
def R_STATUS: uintptr = 0x0008;
def R_IMC: uintptr = 0x00D8;
def R_RCTL: uintptr = 0x0100;
def R_TCTL: uintptr = 0x0400;
def R_TIPG: uintptr = 0x0410;
def R_RDBAL: uintptr = 0x2800;
def R_RDBAH: uintptr = 0x2804;
def R_RDLEN: uintptr = 0x2808;
def R_RDH: uintptr = 0x2810;
def R_RDT: uintptr = 0x2818;
def R_TDBAL: uintptr = 0x3800;
def R_TDBAH: uintptr = 0x3804;
def R_TDLEN: uintptr = 0x3808;
def R_TDH: uintptr = 0x3810;
def R_TDT: uintptr = 0x3818;
def R_MTA: uintptr = 0x5200;
def R_RAL0: uintptr = 0x5400;
def R_RAH0: uintptr = 0x5404;

def RAH_AV: u32 = 1 << 31;
def CTRL_ASDE: u32 = 1 << 5;
def CTRL_SLU: u32 = 1 << 6;
def CTRL_RST: u32 = 1 << 26;
def RCTL_EN: u32 = 1 << 1;
def RCTL_BAM: u32 = 1 << 15;
def RCTL_SECRC: u32 = 1 << 26;
def TCTL_EN: u32 = 1 << 1;
def TCTL_PSP: u32 = 1 << 3;
def TCTL_CT: u32 = 0x0F << 4;
def TCTL_COLD: u32 = 0x40 << 12;
def TX_EOP: u8 = 1;
def TX_IFCS: u8 = 2;
def TX_RS: u8 = 8;

def NRX: size = 32;
def NTX: size = 16;
def BUFSZ: size = 2048;

type rxdesc = struct @packed {
	addr: u64,
	length: u16,
	csum: u16,
	status: u8,
	errors: u8,
	special: u16,
};

type txdesc = struct @packed {
	addr: u64,
	length: u16,
	cso: u8,
	cmd: u8,
	status: u8,
	css: u8,
	special: u16,
};

let mmio: uintptr = 0;
let rxring: uintptr = 0;
let txring: uintptr = 0;
let rxbufs: uintptr = 0;
let txbufs: uintptr = 0;
let rxnext: size = 0;
let txnext: size = 0;

let e1000: nicdev = nicdev {
	name = "e1000",
	mac = [0...],
	link = &e1000_link,
	tx = &e1000_tx,
	poll = &e1000_poll,
};

fn reg32(off: uintptr) u32 = *((mmio + off): *u32);

fn set32(off: uintptr, val: u32) void = {
	*((mmio + off): *u32) = val;
};

fn rxd(i: size) *rxdesc = (rxring + (i * 16): uintptr): *rxdesc;

fn txd(i: size) *txdesc = (txring + (i * 16): uintptr): *txdesc;

fn rxbuf(i: size) uintptr = rxbufs + (i * BUFSZ): uintptr;

fn txbuf(i: size) uintptr = txbufs + (i * BUFSZ): uintptr;

fn e1000_link() bool = (reg32(R_STATUS) & 2) != 0;

fn e1000_probe() (*nicdev | void) = {
	for (let i = 0z; i < len(e1000_ids); i += 1) {
		match (pci_find(E1000_VENDOR, e1000_ids[i])) {
		case let slot: u32 =>
			if (e1000_start(slot)) {
				return &e1000;
			};
		case void => void;
		};
	};
};

fn e1000_start(slot: u32) bool = {
	const bar = pci_read(slot, 0x10);
	const wide = (bar & 6) == 4 && pci_read(slot, 0x14) != 0;
	if ((bar & 1) != 0 || wide || (bar & 0xFFFFFFF0) == 0) {
		return false;
	};
	mmio = (bar & 0xFFFFFFF0): uintptr;
	pci_write(slot, 0x04, pci_read(slot, 0x04) | 0x7);
	paging::map_mmio(mmio, 0x20000);

	set32(R_IMC, 0xFFFFFFFF);
	set32(R_CTRL, reg32(R_CTRL) | CTRL_RST);
	let reset = false;
	for (let i = 0; i < 100000 && !reset; i += 1) {
		architecture::io_wait();
		reset = (reg32(R_CTRL) & CTRL_RST) == 0;
	};
	if (!reset) {
		return false;
	};
	set32(R_IMC, 0xFFFFFFFF);
	set32(R_CTRL, reg32(R_CTRL) | CTRL_SLU | CTRL_ASDE);

	const ral = reg32(R_RAL0);
	const rah = reg32(R_RAH0);
	for (let i = 0u32; i < 4; i += 1) {
		e1000.mac[i] = (ral >> (i * 8)): u8;
	};
	e1000.mac[4] = rah: u8;
	e1000.mac[5] = (rah >> 8): u8;
	set32(R_RAH0, rah | RAH_AV);
	for (let i = 0z; i < 128; i += 1) {
		set32(R_MTA + (i * 4): uintptr, 0);
	};

	rxring = mem::frames_alloc(1);
	txring = mem::frames_alloc(1);
	rxbufs = mem::frames_alloc((NRX * BUFSZ / 4096): u64);
	txbufs = mem::frames_alloc((NTX * BUFSZ / 4096): u64);
	if (rxring == 0 || txring == 0 || rxbufs == 0 || txbufs == 0) {
		mem::release(rxring);
		mem::release(txring);
		mem::release_run(rxbufs, (NRX * BUFSZ / 4096): u64);
		mem::release_run(txbufs, (NTX * BUFSZ / 4096): u64);
		return false;
	};
	for (let i = 0z; i < NRX; i += 1) {
		*rxd(i) = rxdesc { addr = rxbuf(i): u64, ... };
	};
	for (let i = 0z; i < NTX; i += 1) {
		*txd(i) = txdesc { addr = txbuf(i): u64, status = 1, ... };
	};
	rxnext = 0;
	txnext = 0;

	set32(R_RDBAL, rxring: u32);
	set32(R_RDBAH, (rxring >> 32): u32);
	set32(R_RDLEN, (NRX * 16): u32);
	set32(R_RDH, 0);
	set32(R_RDT, (NRX - 1): u32);
	set32(R_RCTL, RCTL_EN | RCTL_BAM | RCTL_SECRC);

	set32(R_TDBAL, txring: u32);
	set32(R_TDBAH, (txring >> 32): u32);
	set32(R_TDLEN, (NTX * 16): u32);
	set32(R_TDH, 0);
	set32(R_TDT, 0);
	set32(R_TIPG, 0x0060200A);
	set32(R_TCTL, TCTL_EN | TCTL_PSP | TCTL_CT | TCTL_COLD);
	return true;
};

fn e1000_tx(frame: []u8) bool = {
	const d = txd(txnext);
	const after = txd((txnext + 1) % NTX);
	if (len(frame) == 0 || len(frame) > BUFSZ
			|| (d.status & after.status & 1) == 0) {
		return false;
	};
	architecture::memcpy(txbuf(txnext), &frame[0]: uintptr, len(frame));
	*d = txdesc {
		addr = txbuf(txnext): u64,
		length = len(frame): u16,
		cmd = TX_EOP | TX_IFCS | TX_RS,
		...
	};
	txnext = (txnext + 1) % NTX;
	set32(R_TDT, txnext: u32);
	return true;
};

fn e1000_poll() size = {
	let n = 0z;
	for (n < 2 * NRX) {
		const d = rxd(rxnext);
		if ((d.status & 1) == 0) {
			break;
		};
		const flen = d.length: size;
		if ((d.status & 2) != 0 && d.errors == 0 && flen <= BUFSZ) {
			handle_frame((rxbuf(rxnext): *[BUFSZ]u8)[..flen]);
		};
		d.status = 0;
		set32(R_RDT, rxnext: u32);
		rxnext = (rxnext + 1) % NRX;
		n += 1;
	};
	return n;
};
