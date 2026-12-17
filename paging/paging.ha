use architecture;
use mem;

def ENTRY_P: u64 = 1;
def ENTRY_W: u64 = 2;
def ENTRY_U: u64 = 4;
def ENTRY_PS: u64 = 0x80;
// Software PTE bit: shared frames stay pinned when a process leaves.
def ENTRY_SH: u64 = 1 << 52;

let boot: uintptr = 0;

// Framebuffer pages above 1 GiB are shared through boot_pdpt.
@symbol("boot_pdpt") let boot_pdpt: [512]u64;

let mmpd: [4]uintptr = [0...];
let mmslot: [4]u64 = [~0u64...];
let mmcount: size = 0;

export fn map_mmio(paddr: uintptr, bytes: u64) void = {
	const base = (paddr: u64) & ~0x1FFFFFu64;
	const slot = (base >> 30) & 0x1FF;
	const first = (base >> 21) & 0x1FF;
	const pages = (bytes + 0x1FFFFF) >> 21;
	let pd: uintptr = 0;
	for (let i = 0z; i < mmcount; i += 1) {
		if (mmslot[i] == slot) {
			pd = mmpd[i];
			break;
		};
	};
	if (pd == 0) {
		if (mmcount >= len(mmpd)) {
			return;
		};
		pd = mem::frames_alloc(1);
		zero(pd, 4096);
		mmpd[mmcount] = pd;
		mmslot[mmcount] = slot;
		mmcount += 1;
	};
	for (let i = 0u64; i < pages; i += 1) {
		set(pd, first + i, ((base + (i << 21)): u64) | ENTRY_P | ENTRY_W | ENTRY_PS);
	};
	boot_pdpt[slot: size] = (pd: u64) | ENTRY_P | ENTRY_W;
	architecture::write_cr3(architecture::read_cr3());
};

export fn map_fb(paddr: uintptr, bytes: u64) void = {
	map_mmio(paddr, bytes);
};

export fn init() void = {
	boot = architecture::read_cr3();
};

export fn kernel() uintptr = boot;

export fn current() uintptr = architecture::read_cr3();

fn zero(p: uintptr, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		*((p + (i: uintptr)): *u8) = 0;
	};
};

fn get(table: uintptr, i: u64) u64 = {
	const p = (table + (i * 8): uintptr): *u64;
	return *p;
};

fn set(table: uintptr, i: u64, v: u64) void = {
	const p = (table + (i * 8): uintptr): *u64;
	*p = v;
};

// Kernel identity-mapped supervisor-only; user window uses 2 MiB slots from
// WIN0. Those physical frames stay reserved for the window.
def WIN0: u64 = 2;
def WINS: u64 = 16;

export fn space_new() uintptr = {
	const pml4 = mem::frames_alloc(1);
	const pdpt = mem::frames_alloc(1);
	const pd = mem::frames_alloc(1);
	const pts = mem::frames_alloc(WINS);
	if (pml4 == 0 || pdpt == 0 || pd == 0 || pts == 0) {
		return 0;
	};
	zero(pml4, 4096);
	zero(pdpt, 4096);
	zero(pd, 4096);
	zero(pts, (WINS * 4096): size);

	for (let i = 0u64; i < 512; i += 1) {
		if (i >= WIN0 && i < WIN0 + WINS) {
			set(pd, i, (pts + (((i - WIN0) * 4096): uintptr)): u64
				| ENTRY_P | ENTRY_W | ENTRY_U);
		} else {
			set(pd, i, (i * 0x200000) | ENTRY_P | ENTRY_W | ENTRY_PS);
		};
	};
	set(pdpt, 0, (pd: u64) | ENTRY_P | ENTRY_W | ENTRY_U);
	for (let i = 0z; i < mmcount; i += 1) {
		set(pdpt, mmslot[i], (mmpd[i]: u64) | ENTRY_P | ENTRY_W);
	};
	set(pml4, 0, (pdpt: u64) | ENTRY_P | ENTRY_W | ENTRY_U);
	return pml4;
};

export fn map_user(
	space: uintptr,
	vaddr: u64,
	paddr: uintptr,
	writable: bool,
) void = {
	const pml4_i = (vaddr >> 39) & 0x1FF;
	const pdpt_i = (vaddr >> 30) & 0x1FF;
	const pd_i = (vaddr >> 21) & 0x1FF;
	const pt_i = (vaddr >> 12) & 0x1FF;
	const pdpt = (get(space, pml4_i) & ~0xFFF): uintptr;
	const pd = (get(pdpt, pdpt_i) & ~0xFFF): uintptr;
	const pt = (get(pd, pd_i) & ~0xFFF): uintptr;
	let e = (paddr: u64) | ENTRY_P | ENTRY_U;
	if (writable) {
		e |= ENTRY_W;
	};
	set(pt, pt_i, e);
};

// Shared frames are released by gfx, not by space_free().
export fn map_user_shared(
	space: uintptr,
	vaddr: u64,
	paddr: uintptr,
) void = {
	map_user(space, vaddr, paddr, true);
	const pml4_i = (vaddr >> 39) & 0x1FF;
	const pdpt_i = (vaddr >> 30) & 0x1FF;
	const pd_i = (vaddr >> 21) & 0x1FF;
	const pt_i = (vaddr >> 12) & 0x1FF;
	const pdpt = (get(space, pml4_i) & ~0xFFF): uintptr;
	const pd = (get(pdpt, pdpt_i) & ~0xFFF): uintptr;
	const pt = (get(pd, pd_i) & ~0xFFF): uintptr;
	set(pt, pt_i, get(pt, pt_i) | ENTRY_SH);
};

export fn flush(vaddr: u64) void = {
	architecture::invlpg(vaddr: uintptr);
};

export fn leave(space: uintptr) void = {
	architecture::write_cr3(space);
};

export fn space_free(space: uintptr) void = {
	const pml4 = space;
	const pdpt = (get(pml4, 0) & ~0xFFF): uintptr;
	const pd = (get(pdpt, 0) & ~0xFFF): uintptr;
	for (let slot = WIN0; slot < WIN0 + WINS; slot += 1) {
		const pt = (get(pd, slot) & ~0xFFF): uintptr;
		if (pt == 0) {
			continue;
		};
		for (let i = 0u64; i < 512; i += 1) {
			const e = get(pt, i);
			if ((e & ENTRY_P) != 0 && (e & ENTRY_U) != 0
					&& (e & ENTRY_SH) == 0) {
				mem::release((e & ~0xFFF): uintptr);
			};
		};
		mem::release(pt);
	};
	mem::release(pd);
	mem::release(pdpt);
	mem::release(pml4);
};

// Copy an address space for fork(). Allocates new frames for user pages
// and maps them identically in the new space. Kernel mappings (above
// WIN0+WINS) are shared. Returns 0 on failure.
export fn space_copy(src: uintptr) uintptr = {
	const dst = space_new();
	if (dst == 0) {
		return 0;
	};
	const src_pdpt = (get(src, 0) & ~0xFFF): uintptr;
	const dst_pdpt = (get(dst, 0) & ~0xFFF): uintptr;
	const src_pd = (get(src_pdpt, 0) & ~0xFFF): uintptr;
	const dst_pd = (get(dst_pdpt, 0) & ~0xFFF): uintptr;
	// Copy user page table pointers (slots WIN0..WIN0+WINS-1)
	for (let slot = WIN0; slot < WIN0 + WINS; slot += 1) {
		const src_pt = (get(src_pd, slot) & ~0xFFF): uintptr;
		if (src_pt == 0) {
			continue;
		};
		const dst_pt = mem::frames_alloc(1);
		if (dst_pt == 0) {
			return 0;
		};
		// Copy page table entries, allocating new frames for user pages
		for (let i = 0u64; i < 512; i += 1) {
			const e = get(src_pt, i);
			if ((e & ENTRY_P) != 0 && (e & ENTRY_U) != 0) {
				if ((e & ENTRY_SH) != 0) {
					// Shared frames: map same physical frame
					set(dst_pt, i, e);
				} else {
					// Private frame: allocate new frame and copy content
					const src_frame = (e & ~0xFFF): uintptr;
					const dst_frame = mem::frames_alloc(1);
					if (dst_frame == 0) {
						return 0;
					};
					architecture::memcpy(dst_frame, src_frame, 4096);
					set(dst_pt, i, (dst_frame: u64) | (e & 0xFFF));
				};
			};
		};
		set(dst_pd, slot, (dst_pt: u64) | ENTRY_P | ENTRY_W | ENTRY_U);
	};
	// Kernel mappings are already set up by space_new (identity + mmio)
	return dst;
};
