use rt;

// Puts Bunix on a disk, so that a machine can be started from it.
//
// The kernel is read out of /dev/kernel, which is the kernel itself, and
// the boot sector is the one the kernel carries. The disk is given a
// partition table: an MBR on an ordinary disk, or a fresh GPT when one was
// already there. The kernel and the filesystem keep the sectors the kernel
// has already reserved for them.

def SECT: u64 = 512;
def KERNLBA: u64 = 2048;
def ALIGN: u64 = 2048;

// Where the record in the boot sector is, and where the partition table
// and the signature go.
def RECOFF: size = 0x180;
def PTTOFF: size = 0x1BE;

// The boot sector reads its second stage from here. On an MBR disk that is
// the old sector 1. On a GPT disk sector 1 holds the GPT header, so the
// stage goes after the partition entries.
def STAGE2_MBR: u64 = 1;
def STAGE2_GPT: u64 = 34;
def GPTENT: size = 128;
def GPTCOUNT: size = 128;

const DISK: str = "/dev/disk";
const KERNEL: str = "/dev/kernel";
const BOOTSEC: str = "/dev/bootsec";
const STAGE2: str = "/dev/stage2";

// The record the kernel writes about the disk, which says how big the disk
// is and where the filesystem on it is.
let drec: [256]u8 = [0...];
let drecn: size = 0;

// GPT metadata is built here rather than on the stack: the partition array
// is sixteen KiB and the installer's stack is best left small.
let gptparts: [GPTCOUNT * GPTENT]u8 = [0...];
let gpthead: [512]u8 = [0...];
// The answer has to outlive the function that reads it, so it is not on the
// stack the next call will reuse.
let answerbuf: [64]u8 = [0...];

export @symbol("main") fn main() void = {
	rt::println("Bunix installer.");
	rt::println("");

	read_disk();
	const nsect = disk_sectors();
	if (nsect == 0) {
		rt::println("There is no disk attached.");
		return;
	};
	const model = text_after("model ");
	const removable = word_is(text_after("removable "), "yes");
	const table = text_after("table ");
	const gpt = word_is(table, "gpt");

	rt::print("Disk:      ");
	rt::println(model);
	rt::print("The disk has ");
	rt::printnum(nsect);
	rt::println(" sectors of 512 bytes.");
	rt::print("Partition table: ");
	rt::println(table);
	if (removable) {
		rt::println("This disk reports as removable. Check that it is the right one.");
	};

	const ksize = kernel_size();
	if (ksize == 0) {
		rt::println("The kernel cannot be read.");
		return;
	};
	const ksect = (ksize + (SECT - 1)) / SECT;
	rt::print("The kernel is ");
	rt::printnum(ksize);
	rt::print(" bytes, which is ");
	rt::printnum(ksect);
	rt::println(" sectors.");

	// The filesystem stays where the kernel has already put it. Moving it
	// would mean copying every file on the disk, and there is nothing to
	// gain from it: the kernel is written before the filesystem begins.
	const dstart = disk_filesystem();
	if (dstart == 0) {
		rt::println("The filesystem cannot be found on the disk.");
		return;
	};
	if (KERNLBA + ksect > dstart) {
		rt::println("The kernel is too big for the room before the");
		rt::println("filesystem. The disk cannot hold Bunix.");
		return;
	};
	if (dstart >= nsect) {
		rt::println("The disk is too small to hold Bunix.");
		return;
	};
	if (gpt && nsect <= 68) {
		rt::println("The disk is too small to hold a GPT.");
		return;
	};

	const stage2 = if (gpt) STAGE2_GPT else STAGE2_MBR;
	rt::println("");
	rt::println("The disk will be made like this:");
	rt::print("  a new ");
	rt::println(if (gpt) "GPT, replacing the old one" else "MBR partition table");
	rt::print("  the second stage, at sector ");
	rt::printnum(stage2);
	rt::println("");
	rt::print("  the kernel, at sector ");
	rt::printnum(KERNLBA);
	rt::println("");
	rt::print("  the filesystem, at sector ");
	rt::printnum(dstart);
	rt::println("");
	rt::println("");
	rt::println("This overwrites the boot area and the partition table.");
	rt::println("Files in the Bunix filesystem keep their contents.");
	rt::print("Write to the disk? (yes/no) ");
	const answer = ask();
	if (!word_is(answer, "yes")) {
		rt::println("Nothing was written.");
		return;
	};

	// The boot sector: the code the kernel carries, the record that says
	// where things are, the partition table, and the signature that tells
	// the BIOS the disk can be started from.
	let sector: [512]u8 = [0...];
	const bs = rt::readfile(BOOTSEC, sector[..]);
	if (bs == 0) {
		rt::println("The boot sector cannot be read.");
		return;
	};
	put32(sector[RECOFF + 8..], KERNLBA);
	put32(sector[RECOFF + 12..], ksect);
	put32(sector[RECOFF + 16..], dstart);
	put32(sector[RECOFF + 20..], 0x1000);
	put32(sector[RECOFF + 44..], stage2);
	if (gpt) {
		sector[RECOFF + 48] = 1;
	};
	for (let i = 0z; i < 64; i += 1) {
		sector[PTTOFF + i] = 0;
	};
	if (gpt) {
		const count: u64 = if (nsect > (0x100000000: u64))
			(0xFFFFFFFF: u64) else nsect - 1;
		partition(sector[PTTOFF..], 0x00, 1, count, 0xEE);
	} else {
		partition(sector[PTTOFF..], 0x80, KERNLBA, ksect, 0x83);
		partition(sector[PTTOFF + 16..], 0x00, dstart, nsect - dstart, 0x83);
	};
	sector[510] = 0x55;
	sector[511] = 0xAA;

	rt::print("Writing the boot sector... ");
	if (rt::writeat(DISK, sector[..], 0) != 512) {
		rt::println("failed.");
		return;
	};
	rt::println("done.");

	if (gpt) {
		rt::print("Writing the GPT... ");
		if (!write_gpt(nsect, ksect, dstart)) {
			rt::println("failed.");
			return;
		};
		rt::println("done.");
	};

	// The second stage of the boot, which the boot sector reads.
	rt::print("Writing the second stage... ");
	let stage: [8192]u8 = [0...];
	const sn = rt::readfile(STAGE2, stage[..]);
	if (sn == 0) {
		rt::println("failed.");
		return;
	};
	if (rt::writeat(DISK, stage[..sn], stage2 * SECT) != sn) {
		rt::println("failed.");
		return;
	};
	rt::println("done.");

	// The kernel itself, in pieces, since it is too big for one buffer.
	rt::print("Writing the kernel... ");
	let buf: [8192]u8 = [0...];
	let off: u64 = 0;
	for (off < ksize) {
		const n = rt::readat(KERNEL, off, buf[..]);
		if (n == 0) {
			rt::println("failed.");
			return;
		};
		if (rt::writeat(DISK, buf[..n], (KERNLBA * SECT) + off) != n) {
			rt::println("failed.");
			return;
		};
		off += (n: u64);
	};
	rt::println("done.");

	rt::println("");
	rt::println("Bunix is on the disk. Take it out, put it in the machine");
	rt::println("you want, and start it from the disk.");
};

// Reads the record the kernel keeps about the disk.
fn read_disk() void = {
	drecn = rt::readfile("/proc/disk", drec[..]);
};

// How many sectors the disk has, or zero when there is none.
fn disk_sectors() u64 = {
	return number_after("sectors ");
};

// Where the filesystem on the disk begins.
fn disk_filesystem() u64 = {
	return number_after("filesystem at ");
};

// Finds the start of a word in the record.
fn find_word(w: str) size = {
	const needle = *(&w: *[]u8);
	let i = 0z;
	for (i < drecn) {
		if (i + len(needle) <= drecn) {
			let same = true;
			for (let j = 0z; j < len(needle); j += 1) {
				if (drec[i + j] != needle[j]) {
					same = false;
					break;
				};
			};
			if (same) {
				return i + len(needle);
			};
		};
		i += 1;
	};
	return drecn;
};

// The number that follows a word in the record.
fn number_after(word: str) u64 = {
	let i = find_word(word);
	let v: u64 = 0;
	let any = false;
	for (i < drecn && drec[i] >= ('0': u8) && drec[i] <= ('9': u8)) {
		v = v * 10 + ((drec[i] - ('0': u8)): u64);
		i += 1;
		any = true;
	};
	if (!any) {
		return 0;
	};
	return v;
};

// The rest of the line after a word in the record.
fn text_after(word: str) str = {
	let i = find_word(word);
	const start = i;
	for (i < drecn && drec[i] != ('\n': u8)) {
		i += 1;
	};
	return *(&drec[start..i]: *str);
};

// Whether two short words are the same.
fn word_is(a: str, b: str) bool = {
	const x = *(&a: *[]u8);
	const y = *(&b: *[]u8);
	if (len(x) != len(y)) {
		return false;
	};
	for (let i = 0z; i < len(x); i += 1) {
		if (x[i] != y[i]) {
			return false;
		};
	};
	return true;
};

// How big the kernel is, in bytes.
fn kernel_size() u64 = {
	let buf: [4096]u8 = [0...];
	let off: u64 = 0;
	for (off < 0x1000000) {
		const n = rt::readat(KERNEL, off, buf[..]);
		if (n < len(buf)) {
			return off + (n: u64);
		};
		off += (n: u64);
	};
	return 0;
};

// One entry of the master boot record. The BIOS does not need the cylinder
// and head numbers, since it is told where the partitions are in sectors,
// but it is given the ones that mean "past the end" so that it does not
// try to work them out.
fn partition(entry: []u8, status: u8, lba: u64, count: u64, kind: u8) void = {
	entry[0] = status;
	entry[1] = 0xFE;
	entry[2] = 0xFF;
	entry[3] = 0xFF;
	entry[4] = kind;
	entry[5] = 0xFE;
	entry[6] = 0xFF;
	entry[7] = 0xFF;
	put32(entry[8..], lba);
	put32(entry[12..], count);
};

// Writes a fresh GPT with the same two areas the MBR layout has. The stage
// lives at sector 34, after the primary partition entries, so a BIOS that
// boots from the protective MBR can still find it.
fn write_gpt(nsect: u64, ksect: u64, dstart: u64) bool = {
	for (let i = 0z; i < len(gptparts); i += 1) {
		gptparts[i] = 0;
	};
	gpt_entry(gptparts[0..GPTENT], KERNLBA, KERNLBA + ksect - 1,
		"Bunix kernel", "BUNIX-KERNEL-GPT", "BUNIX-KERNELGPT1");
	gpt_entry(gptparts[GPTENT..GPTENT * 2], dstart, nsect - 34,
		"Bunix files", "BUNIX-FS-GPT!!!!", "BUNIX-FSGPT00001");
	const partscrc = crc32(gptparts[..]);

	gpt_head(1, nsect - 1, nsect, 2, partscrc);
	if (rt::writeat(DISK, gpthead[..], SECT) != 512) {
		return false;
	};
	if (!gpt_parts(2)) {
		return false;
	};

	gpt_head(nsect - 1, 1, nsect, nsect - 33, partscrc);
	if (!gpt_parts(nsect - 33)) {
		return false;
	};
	return rt::writeat(DISK, gpthead[..], (nsect - 1) * SECT) == 512;
};

fn gpt_parts(start: u64) bool = {
	for (let i = 0z; i < 32; i += 1) {
		const off = i * 512;
		if (rt::writeat(DISK, gptparts[off..off + 512],
				(start + (i: u64)) * SECT) != 512) {
			return false;
		};
	};
	return true;
};

fn gpt_entry(buf: []u8, first: u64, last: u64, name: str,
		kind: str, unique: str) void = {
	put_guid(buf[0..16], kind);
	put_guid(buf[16..32], unique);
	put64(buf[32..40], first);
	put64(buf[40..48], last);
	put64(buf[48..56], 0);
	put_name(buf[56..120], name);
};

fn gpt_head(current: u64, backup: u64, nsect: u64,
		entries: u64, partscrc: u32) void = {
	for (let i = 0z; i < len(gpthead); i += 1) {
		gpthead[i] = 0;
	};
	const sig: [8]u8 = ['E': u8, 'F': u8, 'I': u8, ' ': u8,
		'P': u8, 'A': u8, 'R': u8, 'T': u8];
	for (let i = 0z; i < 8; i += 1) {
		gpthead[i] = sig[i];
	};
	put32(gpthead[8..], 0x00010000);
	put32(gpthead[12..], 92);
	put32(gpthead[16..], 0);
	put32(gpthead[20..], 0);
	put64(gpthead[24..], current);
	put64(gpthead[32..], backup);
	put64(gpthead[40..], 34);
	put64(gpthead[48..], nsect - 34);
	put_guid(gpthead[56..72], "BUNIX-DISK-00001");
	put64(gpthead[72..], entries);
	put32(gpthead[80..], GPTCOUNT);
	put32(gpthead[84..], GPTENT);
	put32(gpthead[88..], partscrc: u64);
	put32(gpthead[16..], crc32(gpthead[..92]): u64);
};

fn put_guid(buf: []u8, text: str) void = {
	const t = *(&text: *[]u8);
	for (let i = 0z; i < 16; i += 1) {
		buf[i] = if (i < len(t)) t[i] else 0;
	};
};

fn put_name(buf: []u8, text: str) void = {
	const t = *(&text: *[]u8);
	for (let i = 0z; i < len(t) && i < 36; i += 1) {
		buf[i * 2] = t[i];
		buf[(i * 2) + 1] = 0;
	};
};

fn crc32(buf: []u8) u32 = {
	let crc = 0xFFFFFFFFu32;
	for (let i = 0z; i < len(buf); i += 1) {
		crc ^= buf[i]: u32;
		for (let j = 0z; j < 8; j += 1) {
			const poly = if ((crc & 1) != 0) 0xEDB88320u32 else 0u32;
			crc = (crc >> 1) ^ poly;
		};
	};
	return crc ^ 0xFFFFFFFFu32;
};

// Numbers written into a buffer, in little-endian order.
fn put16(buf: []u8, v: u64) void = {
	if (len(buf) < 2) {
		return;
	};
	buf[0] = (v & 0xFF): u8;
	buf[1] = ((v >> 8) & 0xFF): u8;
};

fn put32(buf: []u8, v: u64) void = {
	if (len(buf) < 4) {
		return;
	};
	buf[0] = (v & 0xFF): u8;
	buf[1] = ((v >> 8) & 0xFF): u8;
	buf[2] = ((v >> 16) & 0xFF): u8;
	buf[3] = ((v >> 24) & 0xFF): u8;
};

fn put64(buf: []u8, v: u64) void = {
	put32(buf, v);
	put32(buf[4..], v >> 32);
};

// Reads a line from the keyboard.
fn ask() str = {
	let n = 0z;
	for (true) {
		const c = rt::getchar();
		if (c == ('\n': u8) || c == ('\r': u8)) {
			break;
		};
		if (c == 8 || c == 127) {
			if (n > 0) {
				n -= 1;
				rt::print("\b \b");
			};
			continue;
		};
		if (n + 1 < len(answerbuf) && c >= (' ': u8) && c < 0x7F) {
			answerbuf[n] = c;
			n += 1;
			rt::putc(c);
		};
	};
	rt::println("");
	return *(&answerbuf[..n]: *str);
};
