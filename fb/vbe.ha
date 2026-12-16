use architecture;
use paging;

// Fallback when the loader gives no framebuffer: Bochs VBE on QEMU stdvga,
// with the linear window from PCI BAR 0.

def VBE_INDEX: u16 = 0x01CE;
def VBE_DATA: u16 = 0x01CF;

def PCI_ADDR: u16 = 0xCF8;
def PCI_DATA: u16 = 0xCFC;

fn vbereg(idx: u16, val: u16) void = {
	architecture::outw(VBE_INDEX, idx);
	architecture::outw(VBE_DATA, val);
};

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

export fn vbe() bool = vbe_mode(1024, 768);

// Sets an arbitrary Bochs VBE mode on QEMU stdvga; false when no such
// card is present or the mode is out of range.
export fn vbe_mode(want_w: size, want_h: size) bool = {
	if (want_w < 320 || want_w > 4096 || want_h < 200 || want_h > 2160
			|| want_w * want_h > 16777216) {
		return false;
	};
	for (let d = 0u32; d < 32; d += 1) {
		const vid = pci_read(0, d, 0, 0x00) & 0xFFFF;
		if (vid == 0 || vid == 0xFFFF) {
			continue;
		};
		if ((pci_read(0, d, 0, 0x08) >> 16) != 0x0300) {
			continue;
		};
		const raw = pci_read(0, d, 0, 0x10);
		if ((raw & 1) != 0) {
			return false;
		};
		const base = raw & 0xFFFFFFF0;
		if (base == 0) {
			return false;
		};
		// Writing all ones makes a BAR report its size.
		pci_write(0, d, 0, 0x10, 0xFFFFFFFF);
		const mask = pci_read(0, d, 0, 0x10) & 0xFFFFFFF0;
		pci_write(0, d, 0, 0x10, raw);
		let bytes = (~mask) + 1;
		if (bytes < 0x200000) {
			bytes = 0x200000;
		};
		paging::map_fb(base: uintptr, bytes: u64);

		vbereg(0x00, 0xB0C0);
		vbereg(0x01, want_w: u16);
		vbereg(0x02, want_h: u16);
		vbereg(0x03, 32);
		vbereg(0x04, 0x41);
		addr = base: uintptr;
		pitch = want_w * 4;
		fbw = want_w;
		fbh = want_h;
		shadow_init();
		return true;
	};
	return false;
};
