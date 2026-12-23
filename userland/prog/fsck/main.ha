use lib;
use rt;

// Check /mnt filesystem from raw /dev/disk blocks.
// --fix rebuilds the superblock, reclaims leaked blocks, and can repair
// a directory block whose only fault is its checksum.

def SECT: u64 = 512;
def DROOT: u32 = 1;
def SBBACK: size = 32;
def SBLOG: size = 128;
def DENTS: size = 10;
def DGEN: size = 482;
def DCRC: size = 486;
def DNEXT: size = 490;
def DENTSZ: size = 48;
def LOGGEN: size = 0;
def LOGCRC: size = 120;
def LOGLEN: size = 124;
def MAXDIRS: size = 256;
def MAXBLOCKS: u32 = 1048576;

const DISK: str = "/dev/disk";

let drec: [256]u8 = [0...];
let drecn: size = 0;
let nsect: u64 = 0;
let fsstart: u64 = 0;
let dnext: u32 = 2;
let sbgen: u32 = 0;

let sb: [SECT]u8 = [0...];
let dirbuf: [SECT]u8 = [0...];
let fixbuf: [SECT]u8 = [0...];

let mapbase: uintptr = 0;
let mapbytes: u32 = 0;

// Queue walk avoids recursion on damaged loops.
let queue: [MAXDIRS]u32 = [0...];
let visited: [MAXDIRS]u32 = [0...];
let nqueue: size = 0;
let nvisited: size = 0;

let errors: u64 = 0;
let structural: u64 = 0;
let nfiles: u64 = 0;
let ndirs: u64 = 0;
let nblocks: u64 = 0;
let maxblock: u32 = 2;
let wantfix = false;

export @symbol("main") fn main() void = {
	const a = rt::arg();
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const nw = lib::split(*(&a: *[]u8), &words);
	for (let i = 0z; i < nw; i += 1) {
		if (lib::str_eq(words[i], *(&"--fix": *[]u8))) {
			wantfix = true;
		} else {
			rt::println("usage: fsck [--fix]");
			return;
		};
	};

	rt::println("Bunix filesystem check.");
	read_disk();
	nsect = number_after("sectors ");
	fsstart = number_after("filesystem at ");
	if (!word_is(text_after("drive "), "present") || nsect == 0) {
		rt::println("There is no disk attached.");
		return;
	};
	if (fsstart == 0 || fsstart >= nsect) {
		rt::println("The filesystem cannot be found on the disk.");
		return;
	};
	rt::print("disk: ");
	rt::printnum(nsect);
	rt::print(" sectors, filesystem at ");
	rt::printnum(fsstart);
	rt::println("");

	if (!read_fs(0, sb[..])) {
		rt::println("The superblock cannot be read.");
		return;
	};
	let gen1 = 0u32;
	let gen2 = 0u32;
	let next1 = 0u32;
	let next2 = 0u32;
	const ok1 = copy_valid(sb[..], 0, &next1, &gen1);
	const ok2 = copy_valid(sb[..], SBBACK, &next2, &gen2);
	if (ok1 || ok2) {
		if (gen1 >= gen2) {
			dnext = next1;
			sbgen = gen1;
		} else {
			dnext = next2;
			sbgen = gen2;
		};
		rt::print("superblock: ");
		rt::println(if (ok1 && ok2) "two good copies" else "one good copy");
		rt::print("generation ");
		rt::printnum(sbgen: u64);
		rt::print(", next free block ");
		println_num(dnext);
	} else {
		// Both copies bad: bound by disk, --fix can rebuild header.
		bad("both superblock copies are damaged");
		dnext = ((nsect - fsstart): u32);
		if (dnext > MAXBLOCKS) {
			dnext = MAXBLOCKS;
		};
		sbgen = 1;
	};
	if (dnext < 2 || (dnext: u64) > nsect - fsstart || dnext > MAXBLOCKS) {
		bad("the next free block is out of range");
		dnext = ((nsect - fsstart): u32);
		if (dnext > MAXBLOCKS) {
			dnext = MAXBLOCKS;
		};
	};
	if (rle(sb[..], SBLOG + LOGCRC) != crc(sb[SBLOG..SBLOG + LOGCRC])
			&& rle(sb[..], SBLOG + LOGCRC) != 0) {
		rt::println("write-ahead log: checksum is bad");
		structural += 1;
	} else if (rle(sb[..], SBLOG + LOGCRC) != 0) {
		rt::println("write-ahead log: an entry is waiting for the next mount");
	};

	if (!make_map()) {
		return;
	};
	map_set(0, 1);
	map_set(1, 1);
	queue[0] = DROOT;
	nqueue = 1;
	walk();
	report_leaks();

	rt::print("checked ");
	rt::printnum(ndirs);
	rt::print(" directories, ");
	rt::printnum(nfiles);
	rt::print(" files, ");
	rt::printnum(nblocks);
	rt::println(" blocks.");
	if (errors == 0) {
		rt::println("no problems found.");
	} else {
		rt::print("problems: ");
		println_num(errors);
	};

	if (wantfix) {
		fix_superblock(gen1, gen2);
	};
};

// true if the block in dirbuf passes the entry checks walk() makes
fn dir_sane() bool = {
	const cnt = dirbuf[0]: size;
	if (cnt > DENTS) {
		return false;
	};
	for (let i = 0z; i < cnt; i += 1) {
		const off = 1 + i * DENTSZ;
		const typ = dirbuf[off];
		const nlen = dirbuf[off + 1]: size;
		if (typ != 1 && typ != 2 && typ != 3) {
			return false;
		};
		if (nlen == 0 || nlen > 31) {
			return false;
		};
		for (let j = 0z; j < nlen; j += 1) {
			const c = dirbuf[off + 2 + j];
			if (c < 0x20 || c == 0x7F) {
				return false;
			};
		};
		const child = rle(dirbuf[..], off + 34);
		const bytes = rle(dirbuf[..], off + 38);
		if (typ == 2) {
			if (bytes != 0 || child < 2 || child >= dnext) {
				return false;
			};
		} else if (bytes != 0) {
			const need = ((bytes: u64) + 511) / 512;
			if (child < 2 || (child: u64) + need > (dnext: u64)) {
				return false;
			};
		};
	};
	return true;
};

fn walk() void = {
	let head = 0z;
	for (head < nqueue) {
		if (head >= MAXDIRS) {
			bad("too many directories to check");
			return;
		};
		const blk = queue[head];
		head += 1;
		if (seen(blk)) {
			bad_num("directory block visited twice", blk);
			continue;
		};
		if (nvisited >= MAXDIRS) {
			bad("too many directories to check");
			return;
		};
		visited[nvisited] = blk;
		nvisited += 1;
		ndirs += 1;

		if (!read_fs(blk, dirbuf[..])) {
			bad_num("directory block cannot be read", blk);
			continue;
		};
		if (rle(dirbuf[..], DCRC) != crc(dirbuf[..DCRC])) {
			// A block with sane entries and only a stale checksum gets
			// its checksum rewritten, then checks as usual.
			if (!(wantfix && dir_sane())) {
				bad_num("directory block has a bad checksum", blk);
				structural += 1;
				continue;
			};
			wle(dirbuf[..], DCRC, crc(dirbuf[..DCRC]));
			const off = ((fsstart + (blk: u64)) * SECT);
			if (rt::writeat(DISK, dirbuf[..], off) != len(dirbuf)) {
				bad_num("directory checksum could not be written", blk);
				structural += 1;
				continue;
			};
			rt::print("fixed checksum on directory block ");
			println_num(blk: u64);
		};
		const cnt = dirbuf[0]: size;
		if (cnt > DENTS) {
			bad_num("directory has too many entries", blk);
			structural += 1;
			continue;
		};
		claim(blk, 2);
		note(blk);
		for (let i = 0z; i < cnt; i += 1) {
			const off = 1 + i * DENTSZ;
			const typ = dirbuf[off];
			const nlen = dirbuf[off + 1]: size;
			if (typ != 1 && typ != 2 && typ != 3) {
				bad_num("directory entry has a bad type", blk);
				structural += 1;
				continue;
			};
			if (nlen == 0 || nlen > 31) {
				bad_num("directory entry has a bad name", blk);
				structural += 1;
				continue;
			};
			let printable = true;
			for (let j = 0z; j < nlen; j += 1) {
				const c = dirbuf[off + 2 + j];
				if (c < 0x20 || c == 0x7F) {
					printable = false;
				};
			};
			if (!printable) {
				bad_num("directory entry has a bad name", blk);
				structural += 1;
				continue;
			};
			const child = rle(dirbuf[..], off + 34);
			const bytes = rle(dirbuf[..], off + 38);
			if (typ == 2) {
				if (bytes != 0) {
					bad_num("directory has a nonzero length", child);
					structural += 1;
				};
				if (child < 2 || child >= dnext) {
					bad_num("directory block is out of range", child);
					structural += 1;
					continue;
				};
				let queued = false;
				for (let j = 0z; j < nqueue; j += 1) {
					if (queue[j] == child) {
						queued = true;
					};
				};
				if (!queued && nqueue < MAXDIRS) {
					queue[nqueue] = child;
					nqueue += 1;
				} else if (!queued) {
					bad("too many directories to check");
				};
				continue;
			};

			nfiles += 1;
			if (bytes == 0) {
				if (child != 0) {
					bad_num("empty file still has a data block", child);
				};
				continue;
			};
			const need = ((bytes: u64) + 511) / 512;
			const end = (child: u64) + need;
			if (child < 2 || end > (dnext: u64)) {
				bad_num("file blocks are out of range", child);
				structural += 1;
				continue;
			};
			for (let b = child; (b: u64) < end; b += 1) {
				claim(b, 3);
				note(b);
			};
		};
		const chainnext = rle(dirbuf[..], DNEXT);
		if (chainnext != 0) {
			let queued = false;
			for (let j = 0z; j < nqueue; j += 1) {
				if (queue[j] == chainnext) {
					queued = true;
				};
			};
			if (!queued && nqueue < MAXDIRS) {
				queue[nqueue] = chainnext;
				nqueue += 1;
			};
		};
	};
};

fn claim(blk: u32, kind: u8) void = {
	const old = map_get(blk);
	// Root dir can reach block 1, already marked reserved.
	if (old != 0 && !(blk == DROOT && old == 1)) {
		bad_num("block is claimed more than once", blk);
		structural += 1;
		return;
	};
	map_set(blk, kind);
	nblocks += 1;
};

fn note(blk: u32) void = {
	if (blk >= maxblock) {
		maxblock = blk + 1;
	};
};

fn report_leaks() void = {
	let leaked = 0u64;
	for (let b = 2z; b < (dnext: size); b += 1) {
		if (map_get(b: u32) == 0) {
			leaked += 1;
		};
	};
	if (leaked > 0) {
		rt::print("blocks left behind by old writes: ");
		println_num(leaked);
	};
};

fn fix_superblock(g1: u32, g2: u32) void = {
	for (let i = 0z; i < len(fixbuf); i += 1) {
		fixbuf[i] = 0;
	};
	// Keep a valid log for kernel replay.
	const logok = rle(sb[..], SBLOG + LOGCRC) == crc(sb[SBLOG..SBLOG + LOGCRC]);
	if (logok) {
		for (let i = 0z; i < LOGLEN; i += 1) {
			fixbuf[SBLOG + i] = sb[SBLOG + i];
		};
	};
	let next = dnext;
	if (structural == 0 && maxblock < next) {
		next = maxblock;
	};
	let gen = if (g1 >= g2) g1 else g2;
	gen += 1;
	put_copy(fixbuf[..], 0, next, gen);
	put_copy(fixbuf[..], SBBACK, next, gen);
	const off = (fsstart: u64) * SECT;
	if (rt::writeat(DISK, fixbuf[..], off) != len(fixbuf)) {
		rt::println("fsck: the superblock could not be written");
		return;
	};
	for (let i = 0z; i < len(sb); i += 1) {
		sb[i] = 0;
	};
	if (rt::readat(DISK, off, sb[..]) != len(sb)) {
		rt::println("fsck: the new superblock could not be read back");
		return;
	};
	let vnext = 0u32;
	let vgen = 0u32;
	if (!copy_valid(sb[..], 0, &vnext, &vgen)) {
		rt::println("fsck: the new superblock is not valid");
		return;
	};
	rt::println("superblock rebuilt. Reboot to use it.");
};

fn put_copy(b: []u8, base: size, next: u32, gen: u32) void = {
	b[base] = 'B': u8;
	b[base + 1] = 'U': u8;
	b[base + 2] = 'N': u8;
	b[base + 3] = 'X': u8;
	b[base + 4] = '4': u8;
	wle(b, base + 8, DROOT);
	wle(b, base + 12, next);
	wle(b, base + 16, gen);
	wle(b, base + 20, crc(b[base..base + 20]));
};

fn copy_valid(b: []u8, base: size, next: *u32, gen: *u32) bool = {
	if (b[base] != 'B' || b[base + 1] != 'U' || b[base + 2] != 'N'
			|| b[base + 3] != 'X' || b[base + 4] != '4') {
		return false;
	};
	if (rle(b, base + 20) != crc(b[base..base + 20])) {
		return false;
	};
	*next = rle(b, base + 12);
	*gen = rle(b, base + 16);
	return true;
};

fn make_map() bool = {
	mapbytes = dnext;
	if (mapbytes == 0) {
		return false;
	};
	const pages = ((mapbytes: u64) + 4095) / 4096;
	mapbase = rt::page_alloc(pages);
	if (mapbase == 0) {
		rt::println("fsck: out of memory for the block map");
		return false;
	};
	for (let i = 0z; i < (mapbytes: size); i += 1) {
		*((mapbase + (i: uintptr)): *u8) = 0;
	};
	return true;
};

fn map_get(blk: u32) u8 = {
	if (blk >= mapbytes) {
		return 4;
	};
	return *((mapbase + (blk: uintptr)): *u8);
};

fn map_set(blk: u32, v: u8) void = {
	if (blk < mapbytes) {
		*((mapbase + (blk: uintptr)): *u8) = v;
	};
};

fn seen(blk: u32) bool = {
	for (let i = 0z; i < nvisited; i += 1) {
		if (visited[i] == blk) {
			return true;
		};
	};
	return false;
};

fn read_fs(blk: u32, b: []u8) bool = {
	const off = (fsstart + (blk: u64)) * SECT;
	return rt::readat(DISK, off, b) == len(b);
};

fn wle(b: []u8, off: size, v: u32) void = {
	b[off] = v: u8;
	b[off + 1] = (v >> 8): u8;
	b[off + 2] = (v >> 16): u8;
	b[off + 3] = (v >> 24): u8;
};

fn rle(b: []u8, off: size) u32 = {
	return (b[off]: u32) | ((b[off + 1]: u32) << 8)
		| ((b[off + 2]: u32) << 16) | ((b[off + 3]: u32) << 24);
};

fn crc(b: []u8) u32 = {
	let acc = 0xFFFFFFFFu32;
	for (let i = 0z; i < len(b); i += 1) {
		acc ^= b[i]: u32;
		for (let j = 0z; j < 8; j += 1) {
			const poly = if ((acc & 1) != 0) 0xEDB88320u32 else 0u32;
			acc = (acc >> 1) ^ poly;
		};
	};
	return acc ^ 0xFFFFFFFFu32;
};

fn read_disk() void = {
	drecn = rt::readfile("/proc/disk", drec[..]);
};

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

fn number_after(word: str) u64 = {
	let i = find_word(word);
	let v = 0u64;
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

fn text_after(word: str) str = {
	let i = find_word(word);
	const start = i;
	for (i < drecn && drec[i] != ('\n': u8)) {
		i += 1;
	};
	return *(&drec[start..i]: *str);
};

fn word_is(a: str, b: str) bool = {
	const x = *(&a: *[]u8);
	const y = *(&b: *[]u8);
	return lib::str_eq(x, y);
};

fn println_num(n: u64) void = {
	rt::printnum(n);
	rt::println("");
};

fn bad(msg: str) void = {
	rt::print("problem: ");
	rt::println(msg);
	errors += 1;
};

fn bad_num(msg: str, n: u32) void = {
	rt::print("problem: ");
	rt::print(msg);
	rt::print(" ");
	println_num(n: u64);
	errors += 1;
};
