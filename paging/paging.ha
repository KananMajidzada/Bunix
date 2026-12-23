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
	if (bytes == 0) {
		return;
	};
	const base = (paddr: u64) & ~0x1FFFFFu64;
	const slot = (base >> 30) & 0x1FF;
	const first = (base >> 21) & 0x1FF;
	const off = (paddr: u64) & 0x1FFFFFu64;
	if (off > ~0u64 - bytes || bytes + off > ~0u64 - 0x1FFFFFu64) {
		return;
	};
	let pages = (bytes + off + 0x1FFFFF) >> 21;
	if (first + pages > 512) {
		pages = 512 - first;
	};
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
		if (pd == 0) {
			return;
		};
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
		mem::release(pml4);
		mem::release(pdpt);
		mem::release(pd);
		mem::release_run(pts, WINS);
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

fn in_user_window(vaddr: u64) bool = {
	return vaddr >= (WIN0 << 21) && vaddr < ((WIN0 + WINS) << 21);
};

export fn user_ok(space: uintptr, ptr: uintptr, n: size, writable: bool) bool = {
	if (n == 0) {
		return true;
	};
	if (space == 0 || space == boot) {
		return false;
	};
	const start = ptr: u64;
	const sz = n: u64;
	if (sz > ~0u64 - start) {
		return false;
	};
	const end = start + sz;
	if (start < (WIN0 << 21) || end > ((WIN0 + WINS) << 21)) {
		return false;
	};
	const pml4_e = get(space, 0);
	if ((pml4_e & (ENTRY_P | ENTRY_U)) != (ENTRY_P | ENTRY_U)) {
		return false;
	};
	const pdpt = (pml4_e & ~0xFFF): uintptr;
	const pdpt_e = get(pdpt, 0);
	if ((pdpt_e & (ENTRY_P | ENTRY_U)) != (ENTRY_P | ENTRY_U)) {
		return false;
	};
	const pd = (pdpt_e & ~0xFFF): uintptr;
	const want = ENTRY_P | ENTRY_U | (if (writable) ENTRY_W else 0u64);
	let va = start & ~0xFFFu64;
	const last = (end - 1) & ~0xFFFu64;
	for (va <= last) {
		const pd_e = get(pd, (va >> 21) & 0x1FF);
		if ((pd_e & (ENTRY_P | ENTRY_U)) != (ENTRY_P | ENTRY_U)
				|| (pd_e & ENTRY_PS) != 0) {
			return false;
		};
		const pt = (pd_e & ~0xFFF): uintptr;
		const pt_e = get(pt, (va >> 12) & 0x1FF);
		if ((pt_e & want) != want) {
			return false;
		};
		va += 4096;
	};
	return true;
};

export fn map_user(
	space: uintptr,
	vaddr: u64,
	paddr: uintptr,
	writable: bool,
) void = {
	if (space == 0 || !in_user_window(vaddr)) {
		return;
	};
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
	if (space == 0 || !in_user_window(vaddr)) {
		return;
	};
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
	if (space == 0 || space == boot) {
		return;
	};
	const pml4 = space;
	const pdpt = (get(pml4, 0) & ~0xFFF): uintptr;
	if (pdpt == 0) {
		mem::release(pml4);
		return;
	};
	const pd = (get(pdpt, 0) & ~0xFFF): uintptr;
	if (pd != 0) {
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
	};
	mem::release(pdpt);
	mem::release(pml4);
};
