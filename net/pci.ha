use architecture;

def PCI_ADDR: u16 = 0xCF8;
def PCI_DATA: u16 = 0xCFC;

fn pci_addr(slot: u32, reg: u32) u32 = 0x80000000u32 | slot | (reg & 0xFC);

fn pci_read(slot: u32, reg: u32) u32 = {
	architecture::outl(PCI_ADDR, pci_addr(slot, reg));
	return architecture::inl(PCI_DATA);
};

fn pci_write(slot: u32, reg: u32, val: u32) void = {
	architecture::outl(PCI_ADDR, pci_addr(slot, reg));
	architecture::outl(PCI_DATA, val);
};

fn pci_find(vendor: u16, device: u16) (u32 | void) = {
	const want = ((device: u32) << 16) | (vendor: u32);
	for (let dev = 0u32; dev < 256 * 32; dev += 1) {
		const base = dev << 11;
		if ((pci_read(base, 0) & 0xFFFF) == 0xFFFF) {
			continue;
		};
		const multi = (pci_read(base, 0x0C) & 0x800000) != 0;
		const funcs: u32 = if (multi) 8 else 1;
		for (let f = 0u32; f < funcs; f += 1) {
			const slot = base | (f << 8);
			if (pci_read(slot, 0) == want) {
				return slot;
			};
		};
	};
};
