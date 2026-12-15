use architecture;
use mem;
use paging;

// e1000 (82540EM, QEMU's default) over PCI. Polled: no IRQ needed.

def PCI_ADDR: u16 = 0xCF8;
def PCI_DATA: u16 = 0xCFC;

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
let have_nic = false;
let linkup = false;
let mac: [6]u8 = [0...];

let rxring: uintptr = 0;
let txring: uintptr = 0;
let rxbufs: uintptr = 0;
let txbufs: uintptr = 0;
let rxnext: size = 0;
let txnext: size = 0;

fn pci_addr(bus: u32, dev: u32, func: u32, reg: u32) u32 = {
	return 0x80000000u32 | (bus << 16) | (dev << 11) | (func << 8) | (reg & 0xFC);
};

fn pci_read(bus: u32, dev: u32, func: u32, reg: u32) u32 = {
	architecture::outl(PCI_ADDR, pci_addr(bus, dev, func, reg));
	return architecture::inl(PCI_DATA);
};

fn pci_write(bus: u32, dev: u32, func: u32, reg: u32, val: u32) void = {
	architecture::outl(PCI_ADDR, pci_addr(bus, dev, func, reg));
	architecture::outl(PCI_DATA, val);
};

fn reg32(off: uintptr) u32 = {
	return *((mmio + off): *u32);
};

fn set32(off: uintptr, val: u32) void = {
	*((mmio + off): *u32) = val;
};

fn rxd(i: size) *rxdesc = {
	return ((rxring + (i * 16): uintptr): *rxdesc);
};

fn txd(i: size) *txdesc = {
	return ((txring + (i * 16): uintptr): *txdesc);
};

export fn nic_present() bool = return have_nic;

export fn nic_link() bool = return linkup;

export fn nic_mac(i: size) u8 = {
	if (i >= 6) {
		return 0;
	};
	return mac[i];
};

export fn nic_init() bool = {
	let dev = 0u32;
	let found = false;
	for (let d = 0u32; d < 32; d += 1) {
		const id = pci_read(0, d, 0, 0x00);
		if ((id & 0xFFFF) == 0x8086 && (id >> 16) == 0x100E) {
			dev = d;
			found = true;
			break;
		};
	};
	if (!found) {
		return false;
	};
	const bar = pci_read(0, dev, 0, 0x10);
	if ((bar & 1) != 0) {
		return false;
	};
	mmio = (bar & 0xFFFFFFF0): uintptr;
	if (mmio == 0) {
		return false;
	};
	// IO, MEM and bus mastering on.
	pci_write(0, dev, 0, 0x04, pci_read(0, dev, 0, 0x04) | 0x7);
	paging::map_mmio(mmio, 0x20000);

	// Reset, then link up with auto-negotiation considered done.
	set32(R_CTRL, reg32(R_CTRL) | (1 << 26));
	for (let i = 0; i < 100000; i += 1) {
		if ((reg32(R_CTRL) & (1 << 26)) == 0) {
			break;
		};
	};
	set32(R_CTRL, reg32(R_CTRL) | (1 << 6) | (1 << 5));
	set32(R_IMC, 0xFFFFFFFF);
	// Interrupts are polled off; make sure none are enabled.
	set32(0x00D0, 0);

	const ral = reg32(R_RAL0);
	const rah = reg32(R_RAH0);
	mac[0] = (ral & 0xFF): u8;
	mac[1] = ((ral >> 8) & 0xFF): u8;
	mac[2] = ((ral >> 16) & 0xFF): u8;
	mac[3] = ((ral >> 24) & 0xFF): u8;
	mac[4] = (rah & 0xFF): u8;
	mac[5] = ((rah >> 8) & 0xFF): u8;

	// No multicast filtering: promiscuous receive below takes everything.
	for (let i = 0z; i < 128; i += 1) {
		set32(R_MTA + (i * 4): uintptr, 0);
	};

	// Receive ring.
	rxring = mem::frames_alloc(1);
	rxbufs = mem::frames_alloc((NRX * BUFSZ / 4096) + 1);
	if (rxring == 0 || rxbufs == 0) {
		return false;
	};
	for (let i = 0z; i < NRX; i += 1) {
		const d = rxd(i);
		d.addr = (rxbufs + (i * BUFSZ): uintptr): u64;
		d.status = 0;
		d.length = 0;
	};
	// Transmit ring.
	txring = mem::frames_alloc(1);
	txbufs = mem::frames_alloc((NTX * BUFSZ / 4096) + 1);
	if (txring == 0 || txbufs == 0) {
		return false;
	};
	for (let i = 0z; i < NTX; i += 1) {
		const d = txd(i);
		d.addr = (txbufs + (i * BUFSZ): uintptr): u64;
		d.status = 1;
		d.cmd = 0;
		d.length = 0;
	};

	set32(R_RDBAL, rxring: u32);
	set32(R_RDBAH, (rxring >> 32): u32);
	set32(R_RDLEN, (NRX * 16): u32);
	set32(R_RDH, 0);
	set32(R_RDT, (NRX - 1): u32);
	// EN | BAM | promiscuous unicast+multicast, 2048-byte buffers.
	set32(R_RCTL, 0x8002 | 0x8 | 0x10);

	set32(R_TDBAL, txring: u32);
	set32(R_TDBAH, (txring >> 32): u32);
	set32(R_TDLEN, (NTX * 16): u32);
	set32(R_TDH, 0);
	set32(R_TDT, 0);
	// EN | PSP, then inter-packet gaps.
	set32(R_TCTL, 0xA);
	set32(R_TIPG, 0x0060200A);

	have_nic = true;
	linkup = (reg32(R_STATUS) & 2) != 0;
	return true;
};

// Queue one frame for the wire. False when the ring is full.
export fn nic_tx(frame: []u8) bool = {
	if (!have_nic || len(frame) > BUFSZ) {
		return false;
	};
	const hw = reg32(R_TDH): size;
	const tdt = reg32(R_TDT): size;
	let inflight = (tdt + NTX - hw) % NTX;
	if (inflight >= NTX - 1) {
		return false;
	};
	const dst = txbufs + (txnext * BUFSZ): uintptr;
	for (let i = 0z; i < len(frame); i += 1) {
		*((dst + (i: uintptr)): *u8) = frame[i];
	};
	const d = txd(txnext);
	d.length = len(frame): u16;
	d.cso = 0;
	d.css = 0;
	d.special = 0;
	d.cmd = 1 | 2 | 8; // EOP | IFCS | RS
	d.status = 0;
	txnext = (txnext + 1) % NTX;
	set32(R_TDT, txnext: u32);
	inflight += 1;
	return true;
};

// Drain received frames into handle_frame (net.ha). Returns a count.
export fn nic_poll() size = {
	if (!have_nic) {
		return 0;
	};
	let n = 0z;
	for (let k = 0z; k < 64; k += 1) {
		const d = rxd(rxnext);
		if ((d.status & 1) == 0) {
			break;
		};
		let flen = d.length: size;
		if (flen > BUFSZ) {
			flen = BUFSZ;
		};
		const src = rxbufs + (rxnext * BUFSZ): uintptr;
		let frame: [2048]u8 = [0...];
		for (let i = 0z; i < flen; i += 1) {
			frame[i] = *((src + (i: uintptr)): *u8);
		};
		d.status = 0;
		d.length = 0;
		rxnext = (rxnext + 1) % NRX;
		set32(R_RDT, ((rxnext + NRX - 1) % NRX): u32);
		handle_frame(frame[..flen]);
		n += 1;
	};
	return n;
};
