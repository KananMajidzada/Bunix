use architecture;
use block;
use console;
use config_build;
use fb;
use session;
use gfx;
use mem;
use net;
use paging;
use rt;
use sched;
use sound;
use sys;
use user;

// Sized for the /usr/include tree.
def MAXNODE: size = 512;
def MAXHANDLE: size = 16;
def MAXCHILD: size = 128;
def MAXNS: size = 16;
// Grafts are aliases; the namespace does not own the trees.
def MAXMOUNT: size = 8;
def MAXDOCK: size = 8;
def BUFSZ: size = 4096;
def NOCHILD: size = ~0z;
def NOSESSION: size = ~0z;

export type node = struct {
	nam: [32]u8,
	nlen: size,
	isdir: bool,
	nchild: size,
	children: [MAXCHILD]size,
	content: []u8,
	gen: nullable *fn(buf: []u8) size,
	gdsk: nullable *fn(buf: []u8, off: u64, n: size) size,
	writable: bool,
	wdev: nullable *fn(buf: []u8) size,
	wdsk: nullable *fn(data: []u8, off: u64) size,
	wlen: size,
	wbuf: uintptr,
	wcap: size,
	disk: bool,
	dblock: u32,
	dlen: u32,
	dgen: u32,
	// Directory blocks on disk: the first at dblock, the rest chained
	// by the DNEXT word in each block.
	dchain: [16]u32,
	nchain: size,
	// Alias: the posted name stays, walking continues in the target.
	alias: size,
	fsize: u64,
	// When the node last changed, seconds since the epoch. Zero when the
	// clock says nothing sensible.
	mtime: u32,
	// Low twelve bits are the permission bits; the owner id rides in
	// bits 12-15 on disk and in the owner field here.
	mode: u16,
	owner: u8,
	// A symbolic link: walking a path through it continues at its target,
	// which the node's writable buffer holds as its content.
	islink: bool,
};

export type ns = struct {
	root: size,
	cwd: size,
	inuse: [MAXHANDLE]bool,
	hnode: [MAXHANDLE]size,
	owned: bool,
	mount_used: [MAXMOUNT]bool,
	mount_parent: [MAXMOUNT]size,
	mount_child: [MAXMOUNT]size,
};

// Check wire-supplied ids at the boundary; bad values must not become pointers.
let warned_handle: bool = false;
let warned_node: bool = false;

fn bad_handle(fid: size) void = {
	if (warned_handle) {
		return;
	};
	warned_handle = true;
	console::print("fs: handle out of range: ");
	console::printnum(fid: u64);
	console::println("");
};

fn bad_node(id: size) void = {
	if (warned_node) {
		return;
	};
	warned_node = true;
	console::print("fs: node out of range: ");
	console::printnum(id: u64);
	console::println("");
};

fn hold(s: *ns, fid: size, node: size) void = {
	if (fid >= MAXHANDLE) {
		bad_handle(fid);
		return;
	};
	s.inuse[fid] = true;
	s.hnode[fid] = node;
};

fn hget(s: *ns, fid: size) size = {
	if (fid >= MAXHANDLE) {
		bad_handle(fid);
		return NOCHILD;
	};
	const id = s.hnode[fid];
	if (id >= MAXNODE) {
		bad_node(id);
		return NOCHILD;
	};
	return id;
};

let freehead: size = NOCHILD;
let nextfree: [MAXNODE]size = [0...];
let nused: size = 0;

let nodes: [MAXNODE]node = [node {
	nam = [0...], nlen = 0, isdir = false, nchild = 0, children = [0...],
	content = [], gen = null, gdsk = null, writable = false, wdev = null,
	wdsk = null, wlen = 0, wbuf = 0, wcap = 0, disk = false, dblock = 0, dlen = 0,
	dgen = 0, dchain = [0...], nchain = 0, alias = 0, fsize = 0, mtime = 0, mode = 0, owner = 0,
	islink = false,
}...];
let nnodes: size = 0;
let root: size = 0;
let devroot: size = 0;
let procroot: size = 0;
let usrroot: size = 0;
let binroot: size = 0;
let dockroot: size = 0;
let dock_used: [MAXDOCK]bool = [false...];
let dock_owner: [MAXDOCK]size = [0...];
let dock_node: [MAXDOCK]size = [0...];
let dock_nam: [MAXDOCK][32]u8 = [[0...]...];
let dock_nlen: [MAXDOCK]size = [0...];
let nss: [MAXNS]ns = [ns {
	root = 0,
	cwd = 0,
	inuse = [false...],
	hnode = [0...],
	owned = false,
	mount_used = [false...],
	mount_parent = [0...],
	mount_child = [0...],
}...];

let scratch: [BUFSZ]u8 = [0...];
let filebuf: [BUFSZ]u8 = [0...];

def DROOT: u32 = 1;
def DBLK: u32 = 4;
let dnext: u32 = DROOT + 1;
let mntroot: size = 0;

// Two superblock headers plus a write-ahead log for directory entries. Recover
// on mount; never replay the same logged write twice.
def SBBACK: size = 32;
def SBLOG: size = 128;
def SBLOGEND: size = 240;
def DENTS: size = 10;
def DGEN: size = 482;
def DCRC: size = 486;
// Next directory block in the chain, zero at the last block. It sits in
// bytes the checksum never covered, so older disks read as one block.
def DNEXT: size = 490;
def DMAXCHAIN: size = 16;
// One directory entry: type, name length, 32 name bytes, data block,
// length, modification time and mode (with the owner in its top nibble).
def DENTSZ: size = 48;
def LOGGEN: size = 0;
def LOGOP: size = 4;
def LOGPARENT: size = 8;
def LOGIDX: size = 12;
def LOGOLDC: size = 16;
def LOGNEWC: size = 20;
def LOGOLD: size = 24;
def LOGNEW: size = 72;
def LOGCRC: size = 120;
def LOGLEN: size = 124;
let sbgen: u32 = 1;
let sblog: [LOGLEN]u8 = [0...];
// Stop cycles in a corrupt directory.
def DSEEN: size = 512;
let dseen: [DSEEN]u32 = [0...];
let dseenn: size = 0;

// Installed disks record their filesystem start; otherwise it follows the kernel.
let sb_sect: u32 = 0;

// Default filesystem start: first MiB boundary past the kernel at sector 2048.
fn default_sect() u32 = {
	const end = rt::image_base() + rt::image_size();
	const aligned = (end + 0xFFFFF) & ~0xFFFFF;
	return (aligned / 512): u32;
};

def RECOFF: size = 0x180;

fn dsect(blk: u32) u64 = {
	return (sb_sect + blk): u64;
};

fn mknode(name: str, isdir: bool) size = {
	const id = if (freehead != NOCHILD) {
		const id0 = freehead;
		freehead = nextfree[id0];
		yield id0;
	} else {
		const id0 = nnodes;
		nnodes += 1;
		yield id0;
	};
	const nd = &nodes[id];
	nd.nam = [0...];
	const b = *(&name: *[]u8);
	nd.nlen = len(b);
	for (let i = 0z; i < len(b) && i < 32; i += 1) {
		nd.nam[i] = b[i];
	};
	nd.isdir = isdir;
	nd.nchild = 0;
	nd.children = [0...];
	nd.gen = null;
	nd.gdsk = null;
	nd.writable = false;
	nd.wdev = null;
	nd.wdsk = null;
	nd.wlen = 0;
	nd.wbuf = 0;
	nd.wcap = 0;
	nd.disk = false;
	nd.dblock = 0;
	nd.dlen = 0;
	nd.dgen = 0;
	nd.dchain = [0...];
	nd.nchain = 0;
	nd.alias = 0;
	nd.fsize = 0;
	nd.mtime = now_unix();
	nd.mode = if (isdir) 493 else 420;
	nd.owner = 0;
	nd.islink = false;
	nd.content = [];
	nused += 1;
	return id;
};

fn link_into(parent: size, name: []u8, content: []u8) void = {
	let dir = parent;
	let start = 0z;
	for (let i = 0z; i <= len(name); i += 1) {
		if (i == len(name) || name[i] == ('/': u8)) {
			if (i > start) {
				const seg = name[start..i];
				const last = i == len(name);
				let child = find(dir, seg);
				if (child == NOCHILD) {
					child = mknode(*(&seg: *str), !last);
					link_node(dir, child);
				};
				if (last) {
					nodes[child].content = content;
				} else {
					dir = child;
				};
			};
			start = i + 1;
		};
	};
};

fn wcopy(dst: uintptr, src: uintptr, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		*((dst + i): *u8) = *((src + i): *u8);
	};
};

fn wzero(p: uintptr, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		*((p + i): *u8) = 0;
	};
};

// Memory manager hands out whole pages.
fn wreserve(nd: *node, need: size) bool = {
	if (need <= nd.wcap) {
		return true;
	};
	const want = ((need + 4096 - 1) / 4096) * 4096;
	const p = mem::frames_alloc(want / 4096);
	if (p == 0) {
		return false;
	};
	if (nd.wbuf != 0) {
		wcopy(p, nd.wbuf, nd.wlen);
		wzero(p + nd.wcap, want - nd.wcap);
		mem::release(nd.wbuf);
	};
	nd.wbuf = p;
	nd.wcap = want;
	return true;
};

fn free_node(id: size) void = {
	const nd = &nodes[id];
	if (nd.wbuf != 0) {
		mem::release(nd.wbuf);
		nd.wbuf = 0;
		nd.wcap = 0;
	};
	nextfree[id] = freehead;
	freehead = id;
	nused -= 1;
};

fn free_tree(id: size) void = {
	const nd = &nodes[id];
	// Drop the alias, not the tree behind it.
	if (nd.alias != 0) {
		nd.alias = 0;
		nd.nchild = 0;
		nd.children = [0...];
		free_node(id);
		return;
	};
	for (let i = 0z; i < nd.nchild; i += 1) {
		free_tree(nd.children[i]);
	};
	nd.nchild = 0;
	nd.children = [0...];
	free_node(id);
};

fn nodename(id: size) str = {
	return *(&nodes[id].nam[..nodes[id].nlen]: *str);
};

// A full parent must be refused: writing past the child array kills the boot.
fn link_node(parent: size, child: size) bool = {
	const p = &nodes[parent];
	if (p.nchild >= MAXCHILD) {
		bad_node(parent);
		return false;
	};
	p.children[p.nchild] = child;
	p.nchild += 1;
	return true;
};

fn put_str(buf: []u8, s: str) size = {
	const b = *(&s: *[]u8);
	for (let i = 0z; i < len(b); i += 1) {
		buf[i] = b[i];
	};
	return len(b);
};

fn put_num(buf: []u8, v: u64) size = {
	let tmp: [20]u8 = [0...];
	let i = len(tmp);
	if (v == 0) {
		i -= 1;
		tmp[i] = '0': u8;
	} else {
		let n = v;
		for (n > 0) {
			i -= 1;
			tmp[i] = ((n % 10): u8) + ('0': u8);
			n /= 10;
		};
	};
	const k = len(tmp) - i;
	for (let j = 0z; j < k; j += 1) {
		buf[j] = tmp[i + j];
	};
	return k;
};

def ARTPAD: size = 15;

fn version_info(buf: []u8, n: size, line: size) size = {
	let m = n;
	switch (line) {
	case 0 =>
		m += put_str(buf[m..], "bunix@bunix");
	case 1 =>
		m += put_str(buf[m..], "-----------");
	case 2 =>
		m += put_str(buf[m..], "OS: ");
		m += put_str(buf[m..], sys::NAME);
		buf[m] = ' ': u8;
		m += 1;
		m += put_str(buf[m..], sys::VERSION);
	case 3 =>
		m += put_str(buf[m..], "Kernel: ");
		m += put_str(buf[m..], sys::NAME);
		buf[m] = ' ': u8;
		m += 1;
		m += put_str(buf[m..], sys::VERSION);
	case 4 =>
		m += put_str(buf[m..], "Uptime: ");
		m += put_num(buf[m..], architecture::seconds());
		buf[m] = 's': u8;
		m += 1;
	case 5 =>
		m += put_str(buf[m..], "Memory: ");
		m += put_num(buf[m..], mem::free_frames());
		m += put_str(buf[m..], " free of ");
		m += put_num(buf[m..], mem::total_frames());
	case 6 =>
		m += put_str(buf[m..], "Threads: ");
		m += put_num(buf[m..], sched::live(): u64);
	case 7 =>
		m += put_str(buf[m..], "Shell: ush");
	case 8 =>
		m += put_str(buf[m..], "Init: /sh");
	case => void;
	};
	return m;
};

let bootline: [128]u8 = [0...];
let bootline_len: size = 0;

export fn set_cmdline(line: []u8) void = {
	bootline_len = if (len(line) < len(bootline)) len(line) else len(bootline);
	for (let i = 0z; i < bootline_len; i += 1) {
		bootline[i] = line[i];
	};
};

fn gen_cmdline(buf: []u8) size = {
	let n = bootline_len;
	if (n > len(buf)) {
		n = len(buf);
	};
	for (let i = 0z; i < n; i += 1) {
		buf[i] = bootline[i];
	};
	if (n < len(buf)) {
		buf[n] = '\n': u8;
		n += 1;
	};
	return n;
};

fn gen_version(buf: []u8) size = {
	let n = 0z;
	for (let i = 0z; i < len(sys::ART); i += 1) {
		const a = *(&sys::ART[i]: *[]u8);
		for (let j = 0z; j < len(a); j += 1) {
			buf[n] = a[j];
			n += 1;
		};
		let col = len(a);
		for (col < ARTPAD) {
			buf[n] = ' ': u8;
			n += 1;
			col += 1;
		};
		n = version_info(buf, n, i);
		buf[n] = '\n': u8;
		n += 1;
	};
	return n;
};

fn put_num2(buf: []u8, n: u64) size = {
	if (n < 10) {
		buf[0] = '0': u8;
		buf[1] = ('0': u8 + n: u8);
		return 2;
	};
	return put_num(buf, n);
};

// The real-time clock as seconds since the epoch, for file times. Zero
// when the clock says nothing sensible, which reads as 1970 in listings.
fn now_unix() u32 = {
	const c = architecture::read_clock();
	if (c.year < 1970 || c.month < 1 || c.month > 12 || c.day < 1) {
		return 0;
	};
	let y = c.year: i64 - 1;
	if (c.month <= 2) {
		y -= 1;
	};
	const era = y / 400;
	const yoe = y - era * 400;
	const mp: i64 = if (c.month > 2) c.month: i64 - 3 else c.month: i64 + 9;
	const doy = (153 * mp + 2) / 5 + c.day: i64 - 1;
	const doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	const days = era * 146097 + doe - 719468;
	const secs = days * 86400 + c.hour: i64 * 3600
		+ c.min: i64 * 60 + c.sec: i64;
	if (secs < 0) {
		return 0;
	};
	return secs: u32;
};

fn gen_uptime(buf: []u8) size = {
	let n = put_num(buf, architecture::seconds());
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn gen_date(buf: []u8) size = {
	const c = architecture::read_clock();
	let n = put_num(buf, c.year);
	buf[n] = '-': u8;
	n += 1;
	n += put_num2(buf[n..], c.month);
	buf[n] = '-': u8;
	n += 1;
	n += put_num2(buf[n..], c.day);
	buf[n] = ' ': u8;
	n += 1;
	n += put_num2(buf[n..], c.hour);
	buf[n] = ':': u8;
	n += 1;
	n += put_num2(buf[n..], c.min);
	buf[n] = ':': u8;
	n += 1;
	n += put_num2(buf[n..], c.sec);
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn gen_millis(buf: []u8) size = {
	let n = put_num(buf, architecture::millis());
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

// Dimensions of the surface /dev/fb covers for this process.
fn gen_fbgeom(buf: []u8) size = {
	let w: size = 0;
	let h: size = 0;
	gfx::dims(&w, &h);
	if (w == 0 || h == 0) {
		fb::dev_dims(&w, &h);
	};
	let n = put_num(buf, w: u64);
	buf[n] = ' ': u8;
	n += 1;
	n += put_num(buf[n..], h: u64);
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn gen_mem(buf: []u8) size = {
	let n = put_str(buf, "frames free ");
	n += put_num(buf[n..], mem::free_frames());
	n += put_str(buf[n..], " of ");
	n += put_num(buf[n..], mem::total_frames());
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn gen_self(buf: []u8) size = {
	let n = put_str(buf, "pid ");
	n += put_num(buf[n..], sched::running());
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn gen_sessions(buf: []u8) size = return sched::session_list(buf);

fn kernel_gen(buf: []u8, off: u64, n: size) size = {
	return rt::image(buf, off, n);
};

fn bootsec_gen(buf: []u8, off: u64, n: size) size = {
	let got = 0z;
	for (got < n && off + (got: u64) < (len(user::bootsec): u64)) {
		buf[got] = user::bootsec[(off + (got: u64)): size];
		got += 1;
	};
	return got;
};

fn stage2_gen(buf: []u8, off: u64, n: size) size = {
	let got = 0z;
	for (got < n && off + (got: u64) < (len(user::stage2): u64)) {
		buf[got] = user::stage2[(off + (got: u64)): size];
		got += 1;
	};
	return got;
};

fn gen_disk(buf: []u8) size = {
	let n = put_str(buf, "sectors ");
	n += put_num(buf[n..], block::nsect());
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "drive ");
	n += put_str(buf[n..], if (block::present_drive()) "present" else "absent");
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "model ");
	n += put_str(buf[n..], block::model());
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "removable ");
	n += put_str(buf[n..], if (block::is_removable()) "yes" else "no");
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "table ");
	n += put_str(buf[n..], block::table_name());
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "filesystem at ");
	n += put_num(buf[n..], sb_sect: u64);
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "last sector ");
	n += put_num(buf[n..], block::last());
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "last status ");
	n += put_num(buf[n..], block::last_stat(): u64);
	buf[n] = '\n': u8;
	n += 1;
	n += put_str(buf[n..], "last error ");
	n += put_num(buf[n..], block::last_error(): u64);
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn null_write(buf: []u8) size = {
	return len(buf);
};

fn zero_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	let m = n;
	if (m > len(buf)) {
		m = len(buf);
	};
	for (let i = 0z; i < m; i += 1) {
		buf[i] = 0;
	};
	return m;
};

let rng_state: u64 = 0x9E3779B97F4A7C15;

fn rng_next() u64 = {
	if (rng_state == 0) {
		rng_state = architecture::ticks() ^ 0xA5A5A5A5A5A5A5A5;
	};
	rng_state ^= rng_state << 13;
	rng_state ^= rng_state >> 7;
	rng_state ^= rng_state << 17;
	return rng_state ^ architecture::ticks();
};

fn random_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	let m = n;
	if (m > len(buf)) {
		m = len(buf);
	};
	let i = 0z;
	for (i + 8 <= m) {
		const v = rng_next();
		for (let j = 0z; j < 8; j += 1) {
			buf[i + j] = ((v >> ((j * 8): u64)) & 0xFF): u8;
		};
		i += 8;
	};
	if (i < m) {
		const v = rng_next();
		for (let j = 0z; i < m; i += 1) {
			buf[i] = ((v >> ((j * 8): u64)) & 0xFF): u8;
			j += 1;
		};
	};
	return m;
};

fn gen_cpuinfo(buf: []u8) size = {
	let n = put_str(buf, "arch x86_64\n");
	n += put_str(buf[n..], "page 4096\n");
	return n;
};

fn gen_threads(buf: []u8) size = {
	let n = put_str(buf, "threads ");
	n += put_num(buf[n..], sched::live(): u64);
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

fn gen_files(buf: []u8) size = {
	let n = put_str(buf, "nodes in use ");
	n += put_num(buf[n..], nused: u64);
	n += put_str(buf[n..], " of ");
	n += put_num(buf[n..], MAXNODE: u64);
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

def LSZ: u64 = 512;

fn disk_gen(buf: []u8, off: u64, n: size) size = {
	let got = 0z;
	let s = off / LSZ;
	let p = (off % LSZ): size;
	let local: [512]u8 = [0...];
	for (got < n && s < block::nsect()) {
		if (!block::read(s, local[..])) {
			break;
		};
		const take = if (512 - p < n - got) 512 - p else n - got;
		for (let j = 0z; j < take; j += 1) {
			buf[got + j] = local[p + j];
		};
		got += take;
		s += 1;
		p = 0;
	};
	return got;
};

fn disk_wdev(data: []u8, off: u64) size = {
	let wrote = 0z;
	let s = off / LSZ;
	let p = (off % LSZ): size;
	let local: [512]u8 = [0...];
	for (wrote < len(data) && s < block::nsect()) {
		if (!block::read(s, local[..])) {
			break;
		};
		const take = if (512 - p < len(data) - wrote) 512 - p else len(data) - wrote;
		for (let j = 0z; j < take; j += 1) {
			local[p + j] = data[wrote + j];
		};
		if (!block::write(s, local[..])) {
			break;
		};
		wrote += take;
		s += 1;
		p = 0;
	};
	return wrote;
};

// /dev/kbd is a queue of 64-bit key edges: scancode, KEY_UP, KEY_EXT.
// Offsets are ignored; zero bytes means no edge is waiting.
fn kbd_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	let got = 0z;
	for (got + 8 <= n) {
		const e = console::keyev();
		if (e == 0) {
			break;
		};
		for (let i = 0z; i < 8; i += 1) {
			buf[got + i] = ((e >> ((i * 8): u64)) & 0xFF): u8;
		};
		got += 8;
	};
	return got;
};

// /dev/mouse is a queue of 64-bit words: signed dx, dy, then button bits.
// Offsets are ignored; no word comes back when nothing changed.
fn mouse_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	console::poll_mouse();
	let got = 0z;
	for (got + 8 <= n) {
		let e = 0u64;
		if (!console::mouseev(&e)) {
			break;
		};
		for (let i = 0z; i < 8; i += 1) {
			buf[got + i] = ((e >> ((i * 8): u64)) & 0xFF): u8;
		};
		got += 8;
	};
	return got;
};

// Writes land in the process's drawing window, or the screen if it has none.
fn fb_write(data: []u8, off: u64) size = {
	if (sched::is_gfx(sched::current_id())) {
		const wi = sched::current_session();
		if (wi != NOSESSION) {
			return gfx::frame_write(wi, off, data);
		};
		return 0;
	};
	return fb::dev_write(data, off);
};

fn fb_present_write(data: []u8, off: u64) size = {
	return fb::dev_present(data, off);
};

fn fb_read(buf: []u8, off: u64, n: size) size = {
	return fb::dev_read(buf, off, n);
};

// /dev/win: read for picture size, write a name to request a window. Users
// resize it by dragging; programs read the new size here.
fn win_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	if (n < 8) {
		return 0;
	};
	let w = 0z;
	let h = 0z;
	gfx::dims(&w, &h);
	let k = put_num(buf, w: u64);
	buf[k] = ' ': u8;
	k += 1;
	k += put_num(buf[k..], h: u64);
	// Third number names the shared surface.
	buf[k] = ' ': u8;
	k += 1;
	k += put_num(buf[k..], gfx::reply_surface(): u64);
	buf[k] = '\n': u8;
	k += 1;
	return k;
};

fn win_write(data: []u8, off: u64) size = {
	if (off != 0) {
		return 0;
	};
	// New windows take focus; output still goes to the caller's terminal.
	const id = sched::current_id();
	const from = session::target();
	let name = len(data);
	if (name > 32) {
		name = 32;
	};
	let req: [40]u8 = [0...];
	req[0] = name: u8;
	for (let i = 0z; i < name; i += 1) {
		req[1 + i] = data[i];
	};
	req[1 + name] = id: u8;
	req[2 + name] = from: u8;
	gfx::req_write(req[..3 + name], 0);

	architecture::sti();
	for (!gfx::answered()) {
		architecture::pause();
	};
	architecture::cli();
	const wi = gfx::reply_session();
	if (wi == NOSESSION) {
		return 0;
	};
	session::set_target(wi);
	sched::bind_session(id, wi);
	sched::set_gfx(id, true);
	return len(data);
};

fn session_focus_write(data: []u8, off: u64) size = {
	_ = off;
	if (len(data) < 1) {
		return 0;
	};
	session::set_focus(data[0]: size);
	return len(data);
};

// /dev/fbconsole: 0 hands the screen to the compositor, 1 back to text.
fn fb_console_write(data: []u8, off: u64) size = {
	_ = off;
	if (len(data) < 1) {
		return 0;
	};
	console::use_framebuffer(data[0] != 0);
	return len(data);
};

fn session_spawn_write(data: []u8, off: u64) size = {
	_ = off;
	if (len(data) < 1) {
		return 0;
	};
	session::set_spawn(data[0]: size);
	return len(data);
};

fn session_fresh_write(data: []u8, off: u64) size = {
	_ = data;
	_ = off;
	session::set_fresh();
	return 1;
};

fn nextword(data: []u8, at: *size) []u8 = {
	for (*at < len(data) && (data[*at] == (' ': u8)
			|| data[*at] == ('\t': u8) || data[*at] == ('\n': u8))) {
		*at += 1;
	};
	const start = *at;
	for (*at < len(data) && data[*at] != (' ': u8)
			&& data[*at] != ('\t': u8) && data[*at] != ('\n': u8)) {
		*at += 1;
	};
	return data[start..*at];
};

fn word_eq(b: []u8, s: str) bool = {
	const sb = *(&s: *[]u8);
	if (len(b) != len(sb)) {
		return false;
	};
	for (let i = 0z; i < len(b); i += 1) {
		if (b[i] != sb[i]) {
			return false;
		};
	};
	return true;
};

// Returned name points into resolve()'s scratch buffer.
fn parent_of(path: []u8, name: *[]u8) size = {
	const p = resolve(path);
	const b = *(&p: *[]u8);
	let end = len(b);
	for (end > 0 && b[end - 1] == ('/': u8)) {
		end -= 1;
	};
	let start = end;
	for (start > 0 && b[start - 1] != ('/': u8)) {
		start -= 1;
	};
	*name = b[start..end];
	return lookup_abs(b[..start]);
};

// Unweave removes the alias, not the tree behind it.
fn find_name(parent: size, name: []u8) size = {
	if (parent >= MAXNODE || !nodes[parent].isdir) {
		return NOCHILD;
	};
	const nd = &nodes[parent];
	for (let i = 0z; i < nd.nchild; i += 1) {
		const c = nd.children[i];
		if (name_eq(nodename(c), name)) {
			return c;
		};
	};
	return NOCHILD;
};

fn unlink_child(parent: size, child: size) bool = {
	if (parent >= MAXNODE) {
		return false;
	};
	const nd = &nodes[parent];
	for (let i = 0z; i < nd.nchild; i += 1) {
		if (nd.children[i] != child) {
			continue;
		};
		for (let j = i + 1; j < nd.nchild; j += 1) {
			nd.children[j - 1] = nd.children[j];
		};
		nd.nchild -= 1;
		nd.children[nd.nchild] = 0;
		return true;
	};
	return false;
};

// /dev/weave grafts and removes aliases; the borrowed tree is never owned.
fn weave_write(data: []u8, off: u64) size = {
	_ = off;
	let at = 0z;
	const op = nextword(data, &at);
	if (word_eq(op, "weave")) {
		const srcword = nextword(data, &at);
		const dstword = nextword(data, &at);
		if (len(srcword) == 0 || len(dstword) == 0) {
			return 0;
		};
		const src = lookup(srcword);
		if (src == NOCHILD) {
			return 0;
		};
		let nm: []u8 = [];
		const parent = parent_of(dstword, &nm);
		if (parent == NOCHILD || len(nm) == 0
				|| find(parent, nm) != NOCHILD) {
			return 0;
		};
		const s = cur();
		let slot = MAXMOUNT;
		for (let i = 0z; i < MAXMOUNT; i += 1) {
			if (!s.mount_used[i]) {
				slot = i;
				break;
			};
		};
		if (slot == MAXMOUNT) {
			return 0;
		};
		const alias = mknode(*(&nm: *str), nodes[src].isdir);
		nodes[alias].alias = src;
		if (!link_node(parent, alias)) {
			free_node(alias);
			return 0;
		};
		s.mount_used[slot] = true;
		s.mount_parent[slot] = parent;
		s.mount_child[slot] = alias;
		return len(data);
	};
	if (word_eq(op, "unweave")) {
		const dstword = nextword(data, &at);
		if (len(dstword) == 0) {
			return 0;
		};
		let nm: []u8 = [];
		const parent = parent_of(dstword, &nm);
		if (parent == NOCHILD) {
			return 0;
		};
		const alias = find_name(parent, nm);
		if (alias == NOCHILD || nodes[alias].alias == 0) {
			return 0;
		};
		const s = cur();
		for (let i = 0z; i < MAXMOUNT; i += 1) {
			if (!s.mount_used[i] || s.mount_parent[i] != parent
					|| s.mount_child[i] != alias) {
				continue;
			};
			_ = unlink_child(parent, alias);
			free_node(alias);
			s.mount_used[i] = false;
			s.mount_parent[i] = 0;
			s.mount_child[i] = 0;
			return len(data);
		};
	};
	return 0;
};

// Release aliases before the private tree; borrowed trees stay put.
fn weave_release_all(s: *ns) void = {
	for (let i = 0z; i < MAXMOUNT; i += 1) {
		if (!s.mount_used[i]) {
			continue;
		};
		_ = unlink_child(s.mount_parent[i], s.mount_child[i]);
		free_node(s.mount_child[i]);
		s.mount_used[i] = false;
		s.mount_parent[i] = 0;
		s.mount_child[i] = 0;
	};
};

fn dock_find(name: []u8) size = {
	for (let i = 0z; i < MAXDOCK; i += 1) {
		if (!dock_used[i]) {
			continue;
		};
		if (word_eq(dock_nam[i][..dock_nlen[i]], *(&name: *str))) {
			return i;
		};
	};
	return NOCHILD;
};

fn dock_forget(i: size) void = {
	_ = unlink_child(dockroot, dock_node[i]);
	free_node(dock_node[i]);
	dock_used[i] = false;
	dock_owner[i] = 0;
	dock_node[i] = 0;
	dock_nlen[i] = 0;
};

// /dev/dockctl posts and withdraws aliases under /dock.
fn dock_write(data: []u8, off: u64) size = {
	_ = off;
	let at = 0z;
	const op = nextword(data, &at);
	if (word_eq(op, "post")) {
		const name = nextword(data, &at);
		const path = nextword(data, &at);
		if (len(name) == 0 || len(name) > 32 || len(path) == 0) {
			return 0;
		};
		if (dock_find(name) != NOCHILD) {
			return 0;
		};
		const target = lookup(path);
		if (target == NOCHILD || !nodes[target].isdir) {
			return 0;
		};
		let slot = MAXDOCK;
		for (let i = 0z; i < MAXDOCK; i += 1) {
			if (!dock_used[i]) {
				slot = i;
				break;
			};
		};
		if (slot == MAXDOCK) {
			return 0;
		};
		const alias = mknode(*(&name: *str), true);
		nodes[alias].alias = target;
		if (!link_node(dockroot, alias)) {
			free_node(alias);
			return 0;
		};
		dock_used[slot] = true;
		dock_owner[slot] = sched::current_id();
		dock_node[slot] = alias;
		dock_nlen[slot] = len(name);
		for (let i = 0z; i < len(name); i += 1) {
			dock_nam[slot][i] = name[i];
		};
		return len(data);
	};
	if (word_eq(op, "withdraw")) {
		const name = nextword(data, &at);
		const i = dock_find(name);
		if (i == NOCHILD) {
			return 0;
		};
		dock_forget(i);
		return len(data);
	};
	return 0;
};

// Remove posted names when the service exits.
fn dock_release(owner: size) void = {
	for (let i = 0z; i < MAXDOCK; i += 1) {
		if (dock_used[i] && dock_owner[i] == owner) {
			dock_forget(i);
		};
	};
};

fn gfx_dims_write(data: []u8, off: u64) size = {
	_ = off;
	if (len(data) < 16) {
		return 0;
	};
	let w = 0u64;
	let h = 0u64;
	for (let i = 0z; i < 8; i += 1) {
		w |= (data[i]: u64) << ((i * 8): u64);
		h |= (data[8 + i]: u64) << ((i * 8): u64);
	};
	gfx::set_dims(w: size, h: size);
	return len(data);
};

// /dev/speaker: "duration_ms hz" pairs; 0 hz is a rest. The write blocks until
// the tune finishes. Non-numbers end it.
fn speaker_write(data: []u8, off: u64) size = {
	_ = off;
	let i = 0z;
	let total = 0u64;
	for (i < len(data)) {
		for (i < len(data) && spk_ws(data[i])) {
			i += 1;
		};
		if (i >= len(data)) {
			break;
		};
		let dur = 0u64;
		let j = i;
		if (!spk_atoi(data, i, &j, &dur)) {
			break;
		};
		i = j;
		for (i < len(data) && spk_ws(data[i])) {
			i += 1;
		};
		let pitch = 0u64;
		if (!spk_atoi(data, i, &j, &pitch)) {
			break;
		};
		i = j;
		if (dur > 60000) {
			dur = 60000;
		};
		if (total + dur > 30000) {
			break;
		};
		total += dur;
		sound::tone(pitch, dur);
	};
	return len(data);
};

fn spk_atoi(s: []u8, i: size, j: *size, v: *u64) bool = {
	let k = i;
	for (k < len(s) && s[k] >= ('0': u8) && s[k] <= ('9': u8)) {
		k += 1;
	};
	if (k == i) {
		return false;
	};
	let acc = 0u64;
	for (let n = i; n < k; n += 1) {
		// Ignore digits past the eighth.
		if (acc < 10000000) {
			acc = (acc * 10) + ((s[n] - ('0': u8)): u64);
		};
	};
	*j = k;
	*v = acc;
	return true;
};

fn spk_ws(c: u8) bool = {
	return c == (' ': u8) || c == ('\n': u8) || c == ('\t': u8)
		|| c == ('\r': u8);
};

// On-disk format: two checked superblock headers and one directory log.
// BUNX4 carries times and modes in each entry and chains full
// directories over several blocks; BUNX3 disks are not read.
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

fn dcrc(b: []u8) u32 = {
	let crc = 0xFFFFFFFFu32;
	for (let i = 0z; i < len(b); i += 1) {
		crc ^= b[i]: u32;
		for (let j = 0z; j < 8; j += 1) {
			const poly = if ((crc & 1) != 0) 0xEDB88320u32 else 0u32;
			crc = (crc >> 1) ^ poly;
		};
	};
	return crc ^ 0xFFFFFFFFu32;
};

fn sb_copy(b: []u8, base: size, gen: u32) void = {
	for (let i = 0z; i < 32; i += 1) {
		b[base + i] = 0;
	};
	b[base] = 'B': u8;
	b[base + 1] = 'U': u8;
	b[base + 2] = 'N': u8;
	b[base + 3] = 'X': u8;
	b[base + 4] = '4': u8;
	wle(b, base + 8, DROOT);
	wle(b, base + 12, dnext);
	wle(b, base + 16, gen);
	wle(b, base + 20, dcrc(b[base..base + 20]));
};

fn sb_copy_gen(b: []u8, base: size, next: *u32) u32 = {
	if (b[base] != 'B' || b[base + 1] != 'U' || b[base + 2] != 'N'
			|| b[base + 3] != 'X' || b[base + 4] != '4') {
		return 0;
	};
	if (rle(b, base + 20) != dcrc(b[base..base + 20])) {
		return 0;
	};
	*next = rle(b, base + 12);
	return rle(b, base + 16);
};

fn sb_write() bool = {
	let b: [512]u8 = [0...];
	sb_copy(b, 0, sbgen);
	sb_copy(b, SBBACK, sbgen);
	for (let i = 0z; i < LOGLEN; i += 1) {
		b[SBLOG + i] = sblog[i];
	};
	return block::write(dsect(0), b[..]);
};

fn sb_read() bool = {
	let b: [512]u8 = [0...];
	if (!block::read(dsect(0), b[..])) {
		return false;
	};
	let n1 = 0u32;
	let n2 = 0u32;
	const g1 = sb_copy_gen(b, 0, &n1);
	const g2 = sb_copy_gen(b, SBBACK, &n2);
	if (g1 == 0 && g2 == 0) {
		return false;
	};
	if (g1 >= g2) {
		dnext = n1;
		sbgen = g1;
	} else {
		dnext = n2;
		sbgen = g2;
	};
	for (let i = 0z; i < LOGLEN; i += 1) {
		sblog[i] = b[SBLOG + i];
	};
	if (!log_valid(sblog[..])) {
		log_zero();
	};
	return true;
};

fn log_zero() void = {
	for (let i = 0z; i < LOGLEN; i += 1) {
		sblog[i] = 0;
	};
};

fn log_valid(buf: []u8) bool = {
	return rle(buf, LOGCRC) == dcrc(buf[..LOGCRC]);
};

fn log_set(gen: u32, parent: u32, idx: size, old: []u8, new: []u8,
		oldcnt: size, newcnt: size) void = {
	log_zero();
	wle(sblog, LOGGEN, gen);
	wle(sblog, LOGOP, 1);
	wle(sblog, LOGPARENT, parent);
	wle(sblog, LOGIDX, idx: u32);
	wle(sblog, LOGOLDC, oldcnt: u32);
	wle(sblog, LOGNEWC, newcnt: u32);
	for (let i = 0z; i < DENTSZ; i += 1) {
		sblog[LOGOLD + i] = old[i];
		sblog[LOGNEW + i] = new[i];
	};
	wle(sblog, LOGCRC, dcrc(sblog[..LOGCRC]));
};

fn log_done(gen: u32) void = {
	log_zero();
	if (gen > sbgen) {
		sbgen = gen;
	};
	_ = sb_write();
};

fn entry_put(b: []u8, off: size, typ: u8, name: []u8,
		dblock: u32, dlen: u32, mtime: u32, mode: u16) void = {
	for (let i = 0z; i < DENTSZ; i += 1) {
		b[off + i] = 0;
	};
	b[off] = typ;
	const n = if (len(name) < 32) len(name) else 32z;
	b[off + 1] = n: u8;
	for (let i = 0z; i < n; i += 1) {
		b[off + 2 + i] = name[i];
	};
	wle(b, off + 34, dblock);
	wle(b, off + 38, dlen);
	wle(b, off + 42, mtime);
	b[off + 46] = mode: u8;
	b[off + 47] = (mode >> 8): u8;
};

fn entry_from_node(b: []u8, off: size, id: size) void = {
	const cn = &nodes[id];
	const typ: u8 = if (cn.islink) 3 else if (cn.isdir) 2 else 1;
	const packed = cn.mode | ((cn.owner: u16) << 12);
	entry_put(b, off, typ, cn.nam[..cn.nlen],
		cn.dblock, cn.dlen, cn.mtime, packed);
};

// Clear the log in both copies before finishing recovery: replay must happen once.
fn recover_log() void = {
	if (!log_valid(sblog[..]) || rle(sblog, LOGOP) == 0) {
		return;
	};
	const gen = rle(sblog, LOGGEN);
	const parent = rle(sblog, LOGPARENT);
	if (parent != DROOT && parent >= dnext) {
		log_zero();
		return;
	};
	let b: [512]u8 = [0...];
	if (!block::read(dsect(parent), b[..])) {
		return;
	};
	const idx = rle(sblog, LOGIDX): size;
	if (idx >= MAXCHILD) {
		return;
	};
	let blk = parent;
	let steps = idx / DENTS;
	for (steps > 0) {
		const nxt = rle(b, DNEXT);
		if (nxt == 0) {
			return;
		};
		blk = nxt;
		steps -= 1;
		if (!block::read(dsect(blk), b[..])) {
			return;
		};
	};
	const applied = rle(b, DCRC) == dcrc(b[..DCRC]) && rle(b, DGEN) == gen;
	if (!applied) {
		const blkidx = idx / DENTS;
		const oldtotal = rle(sblog, LOGOLDC): size;
		let bcnt = 0z;
		if (oldtotal > blkidx * DENTS) {
			bcnt = oldtotal - blkidx * DENTS;
			if (bcnt > DENTS) {
				bcnt = DENTS;
			};
		};
		b[0] = bcnt: u8;
		const off = 1 + (idx % DENTS) * DENTSZ;
		for (let i = 0z; i < DENTSZ; i += 1) {
			b[off + i] = sblog[LOGOLD + i];
		};
		wle(b, DGEN, gen + 1);
		wle(b, DCRC, dcrc(b[..DCRC]));
		if (!block::write(dsect(blk), b[..])) {
			return;
		};
	};
	console::println("fs: recovered an interrupted directory write");
	log_done(gen + 1);
};

fn dalloc() u32 = {
	const blk = dnext;
	dnext += 1;
	_ = sb_write();
	return blk;
};

fn dfind_parent(id: size) size = {
	for (let p = 0z; p < nnodes; p += 1) {
		const nd = &nodes[p];
		if (!nd.isdir) {
			continue;
		};
		for (let i = 0z; i < nd.nchild; i += 1) {
			if (nd.children[i] == id) {
				return p;
			};
		};
	};
	return NOCHILD;
};

fn dfind_index(parent: size, id: size) size = {
	const nd = &nodes[parent];
	for (let i = 0z; i < nd.nchild; i += 1) {
		if (nd.children[i] == id) {
			return i;
		};
	};
	return NOCHILD;
};

fn dir_build_block(id: size, b: []u8, gen: u32, start: size, cnt: size,
		nextblk: u32) void = {
	const nd = &nodes[id];
	for (let i = 0z; i < 512; i += 1) {
		b[i] = 0;
	};
	b[0] = cnt: u8;
	for (let i = 0z; i < cnt; i += 1) {
		entry_from_node(b[..], 1 + i * DENTSZ, nd.children[start + i]);
	};
	wle(b, DGEN, gen);
	wle(b, DCRC, dcrc(b[..DCRC]));
	wle(b, DNEXT, nextblk);
};

// Writes every block in the directory chain, growing it with fresh
// blocks when the entries no longer fit. Extra blocks from a shrink
// stay allocated (the allocator only ever moves forward) but leave
// the chain.
fn dsave_dir_gen(id: size, gen: u32) bool = {
	const nd = &nodes[id];
	let need = (nd.nchild + DENTS - 1) / DENTS;
	if (need == 0) {
		need = 1;
	};
	if (need > DMAXCHAIN) {
		return false;
	};
	if (nd.dblock == 0) {
		nd.dblock = dalloc();
	};
	if (nd.nchain == 0) {
		nd.dchain[0] = nd.dblock;
		nd.nchain = 1;
	};
	for (nd.nchain < need) {
		nd.dchain[nd.nchain] = dalloc();
		nd.nchain += 1;
	};
	let b: [512]u8 = [0...];
	for (let bi = 0z; bi < need; bi += 1) {
		const start = bi * DENTS;
		let cnt = 0z;
		if (nd.nchild > start) {
			cnt = nd.nchild - start;
			if (cnt > DENTS) {
				cnt = DENTS;
			};
		};
		const nextblk: u32 = if (bi + 1 < need) nd.dchain[bi + 1] else 0;
		dir_build_block(id, b[..], gen, start, cnt, nextblk);
		if (!block::write(dsect(nd.dchain[bi]), b[..])) {
			return false;
		};
	};
	nodes[id].dgen = gen;
	return true;
};

fn dsave_dir(id: size) bool = {
	return dsave_dir_gen(id, nodes[id].dgen + 1);
};

fn dpull(id: size) void = {
	const nd = &nodes[id];
	if (nd.dlen == 0) {
		return;
	};
	// Reserve the whole buffer before copying sectors in.
	const todo = nd.dlen: size;
	if (!wreserve(nd, todo)) {
		return;
	};
	let loc: [512]u8 = [0...];
	let got = 0z;
	let blk = nd.dblock;
	for (got < todo) {
		if (!block::read(dsect(blk), loc[..])) {
			break;
		};
		const take = if (512z < todo - got) 512z else todo - got;
		for (let i = 0z; i < take; i += 1) {
			*((nd.wbuf + (got + i)): *u8) = loc[i];
		};
		got += take;
		blk += 1;
	};
	nd.wlen = got;
};

fn dload_dir(id: size, blk: u32) void = {
	let cur = blk;
	let first = true;
	for (cur != 0) {
		if (dseenn >= DSEEN || nnodes >= MAXNODE - 8) {
			return;
		};
		let seen = false;
		for (let i = 0z; i < dseenn; i += 1) {
			if (dseen[i] == cur) {
				seen = true;
			};
		};
		if (seen) {
			console::print("fs: directory loop at block ");
			console::printnum(cur: u64);
			console::println("");
			return;
		};
		dseen[dseenn] = cur;
		dseenn += 1;
		let b: [512]u8 = [0...];
		if (!block::read(dsect(cur), b[..])) {
			return;
		};
		const cnt = b[0]: size;
		if (cnt > DENTS || rle(b, DCRC) != dcrc(b[..DCRC])) {
			console::print("fs: bad directory block ");
			console::printnum(cur: u64);
			console::println("");
			return;
		};
		if (first) {
			nodes[id].dgen = rle(b, DGEN);
			first = false;
		};
		if (nodes[id].nchain < DMAXCHAIN) {
			nodes[id].dchain[nodes[id].nchain] = cur;
			nodes[id].nchain += 1;
		};
		const next = rle(b, DNEXT);
		for (let i = 0z; i < cnt; i += 1) {
			const off = 1 + i * DENTSZ;
			const isdir = b[off] == 2;
			const nlen = b[off + 1]: size;
			if (nlen == 0 || nlen > 31) {
				continue;
			};
			const nm = b[off + 2..off + 2 + nlen];
			const child = mknode(*(&nm: *str), isdir);
			nodes[child].disk = true;
			nodes[child].dblock = rle(b, off + 34);
			nodes[child].dlen = rle(b, off + 38);
			nodes[child].mtime = rle(b, off + 42);
			const packed = (b[off + 46]: u16) | ((b[off + 47]: u16) << 8);
			nodes[child].mode = packed & 0xFFF;
			nodes[child].owner = ((packed >> 12) & 0xF): u8;
			nodes[child].islink = b[off] == 3;
			if (isdir) {
				link_node(id, child);
				dload_dir(child, nodes[child].dblock);
			} else {
				nodes[child].writable = true;
				dpull(child);
				link_node(id, child);
			};
		};
		cur = next;
	};
};

fn dstore(id: size) bool = {
	const nd = &nodes[id];
	const parent = dfind_parent(id);
	if (parent == NOCHILD) {
		return false;
	};
	const idx = dfind_index(parent, id);
	if (idx == NOCHILD || idx >= MAXCHILD) {
		return false;
	};
	let oldent: [DENTSZ]u8 = [0...];
	entry_from_node(oldent[..], 0, id);
	let newent: [DENTSZ]u8 = [0...];
	// Zero length truncates. A rewrite that fits the blocks the file
	// already owns goes back into them instead of leaking a fresh run;
	// the logged directory entry still guards the name and length, so a
	// torn rewrite can only show fewer bytes through the old entry.
	const need = ((nd.wlen + 511) / 512): u32;
	let first = 0u32;
	if (need == 0) {
		nd.dblock = 0;
		nd.dlen = 0;
	};
	if (need > 0) {
		const have = ((nd.dlen + 511) / 512): u32;
		if (nd.dblock != 0 && nd.dlen != 0 && need <= have) {
			first = nd.dblock;
		} else {
			first = dnext;
			dnext += need;
		};
		_ = sb_write();
		nd.dblock = first;
	};
	let b: [512]u8 = [0...];
	let pos = 0z;
	for (let blk = first; blk < first + need; blk += 1) {
		for (let j = 0z; j < 512; j += 1) {
			b[j] = 0;
		};
		const take = if (512z < nd.wlen - pos) 512z else nd.wlen - pos;
		for (let j = 0z; j < take; j += 1) {
			b[j] = *((nd.wbuf + (pos + j)): *u8);
		};
		if (!block::write(dsect(blk), b[..])) {
			return false;
		};
		pos += take;
		if (pos >= nd.wlen) {
			break;
		};
	};
	nd.dlen = nd.wlen: u32;
	entry_from_node(newent[..], 0, id);
	const gen = nodes[parent].dgen + 1;
	log_set(gen, nodes[parent].dblock, idx, oldent[..], newent[..],
		nodes[parent].nchild, nodes[parent].nchild);
	if (!dsave_dir_gen(parent, gen)) {
		return false;
	};
	log_done(gen + 1);
	return true;
};

fn dmount() void = {
	if (!block::present_drive()) {
		return;
	};
	mntroot = mknode("mnt", true);
	nodes[mntroot].disk = true;
	nodes[mntroot].dblock = DROOT;
	link_node(root, mntroot);
	let rec: [512]u8 = [0...];
	sb_sect = default_sect();
	if (block::read(0, rec[..])) {
		if (rec[RECOFF] == 'B' && rec[RECOFF + 1] == 'U'
				&& rec[RECOFF + 2] == 'N' && rec[RECOFF + 3] == 'I'
				&& rec[RECOFF + 4] == 'X') {
			sb_sect = rle(rec, RECOFF + 0x10);
		};
	};
	if (sb_read()) {
		recover_log();
		dseenn = 0;
		dload_dir(mntroot, DROOT);
	} else {
		sbgen = 1;
		log_zero();
		_ = sb_write();
		_ = dsave_dir(mntroot);
	};
};

export fn init() void = {
	root = mknode("/", true);
	const dev = mknode("dev", true);
	const proc = mknode("proc", true);
	devroot = dev;
	procroot = proc;
	link_node(root, dev);
	link_node(root, proc);

	// /tuxhello is the TuxBun smoke-test binary (a static Linux ELF).
	const tux = mknode("tuxhello", false);
	nodes[tux].content = user::tuxhellos[0].bytes;
	link_node(root, tux);

	// /sigtest is the TuxBun signal-delivery test binary (a static Linux ELF).
	const sig = mknode("sigtest", false);
	nodes[sig].content = user::sigtests[0].bytes;
	link_node(root, sig);

	// /futex_test is the TuxBun futex absolute-timeout test binary.
	const fut = mknode("futex_test", false);
	nodes[fut].content = user::futex_tests[0].bytes;
	link_node(root, fut);

	// /socktest is the TuxBun socket syscall test binary.
	const sock = mknode("socktest", false);
	nodes[sock].content = user::socktests[0].bytes;
	link_node(root, sock);

	// /sockopt is the TuxBun getsockopt/getsockname/getpeername test binary.
	const sockopt = mknode("sockopt", false);
	nodes[sockopt].content = user::sockopts[0].bytes;
	link_node(root, sockopt);

	// /polltest is the TuxBun poll/epoll test binary.
	const poll = mknode("polltest", false);
	nodes[poll].content = user::polltests[0].bytes;
	link_node(root, poll);

	// /inotify_test is the TuxBun inotify test binary.
	const inotify_test = mknode("inotify_test", false);
	nodes[inotify_test].content = user::inotify_tests[0].bytes;
	link_node(root, inotify_test);

	// /fstest is the TuxBun filesystem syscall test binary.
	const fstest = mknode("fstest", false);
	nodes[fstest].content = user::fstests[0].bytes;
	link_node(root, fstest);

	// /capp is a real static Linux C application.
	const capp = mknode("capp", false);
	nodes[capp].content = user::capps[0].bytes;
	link_node(root, capp);

	// /hello is a real static Linux C application.
	const hello = mknode("hello", false);
	nodes[hello].content = user::hellos[0].bytes;
	link_node(root, hello);

	// /lib/ld-linux-x86-64.so.2 is the TuxBun dynamic linker.
	const libdir = mknode("lib", true);
	link_node(root, libdir);
	const ldso = mknode("ld-linux-x86-64.so.2", false);
	nodes[ldso].content = user::ldsos[0].bytes;
	link_node(libdir, ldso);

	// /dynhello is a dynamic ELF test binary.
	const dh = mknode("dynhello", false);
	nodes[dh].content = user::dynhellos[0].bytes;
	link_node(root, dh);

	// /httpd is a static Linux HTTP server (serves on port 8080).
	const httpd = mknode("httpd", false);
	nodes[httpd].content = user::httpds[0].bytes;
	link_node(root, httpd);

	// /httpserve is a self-contained static Linux HTTP server+client demo.
	const httpserve = mknode("httpserve", false);
	nodes[httpserve].content = user::httpserves[0].bytes;
	link_node(root, httpserve);

	// /test1 minimal ELF test
	const test1 = mknode("test1", false);
	nodes[test1].content = user::test1s[0].bytes;
	link_node(root, test1);

	// Ported programs expect /tmp to exist.
	link_node(root, mknode("tmp", true));

	// /apps/<name> holds each program's image and data. Names match by last
	// path element.
	const apps = mknode("apps", true);
	link_node(root, apps);
	const doomdir = mknode("doom", true);
	link_node(apps, doomdir);
	const wad = mknode("doom1.wad", false);
	nodes[wad].content = user::wad();
	link_node(doomdir, wad);
	const doomimg = mknode("doom", false);
	nodes[doomimg].content = [];
	for (let i = 0z; i < len(user::programs); i += 1) {
		if (user::programs[i].nam == "doom") {
			nodes[doomimg].fsize = user::programs[i].bytes: u64;
		};
	};
	link_node(doomdir, doomimg);

	// /usr/include and /usr/src come from tools/embed.py.
	const usr = mknode("usr", true);
	link_node(root, usr);
	usrroot = usr;
	const inc = mknode("include", true);
	link_node(usr, inc);
	for (let i = 0z; i < len(user::headers); i += 1) {
		link_into(inc, *(&user::headers[i].nam: *[]u8), user::headers[i].bytes);
	};

	const lib = mknode("lib", true);
	link_node(usr, lib);
	for (let i = 0z; i < len(user::crts); i += 1) {
		const id = mknode(*(&user::crts[i].nam: *str), false);
		nodes[id].content = user::crts[i].bytes;
		link_node(lib, id);
	};
	for (let i = 0z; i < len(user::libcs); i += 1) {
		const id = mknode(*(&user::libcs[i].nam: *str), false);
		nodes[id].content = user::libcs[i].bytes;
		link_node(lib, id);
	};

	const share = mknode("src", true);
	link_node(usr, share);
	for (let i = 0z; i < len(user::srcs); i += 1) {
		const c = mknode(*(&user::srcs[i].nam: *str), false);
		nodes[c].content = user::srcs[i].bytes;
		link_node(share, c);
	};
	// Tool sources live in the kernel like headers do.
	for (let i = 0z; i < len(user::csrcs); i += 1) {
		link_into(share, *(&user::csrcs[i].nam: *[]u8), user::csrcs[i].bytes);
	};

	// /dock holds posted service aliases.
	const dock = mknode("dock", true);
	link_node(root, dock);
	dockroot = dock;

	const bin = mknode("bin", true);
	link_node(root, bin);
	binroot = bin;
	// /bin names come from the loader's image table.
	for (let i = 0z; i < len(user::programs); i += 1) {
		const nm = *(&user::programs[i].nam: *str);
		const id = mknode(nm, false);
		nodes[id].content = [];
		nodes[id].fsize = user::programs[i].bytes: u64;
		link_node(bin, id);
	};

	const nullnode = mknode("null", false);
	nodes[nullnode].wdev = &null_write;
	link_node(dev, nullnode);
	const zero = mknode("zero", false);
	nodes[zero].gdsk = &zero_read;
	link_node(dev, zero);
	const random = mknode("random", false);
	nodes[random].gdsk = &random_read;
	link_node(dev, random);
	const urandom = mknode("urandom", false);
	nodes[urandom].gdsk = &random_read;
	link_node(dev, urandom);

	const cons = mknode("cons", false);
	nodes[cons].wdev = &console::write;
	link_node(dev, cons);

	const note = mknode("note", false);
	nodes[note].writable = true;
	link_node(dev, note);

	const disk = mknode("disk", false);
	nodes[disk].gdsk = &disk_gen;
	nodes[disk].wdsk = &disk_wdev;
	link_node(dev, disk);

	const kernel = mknode("kernel", false);
	nodes[kernel].gdsk = &kernel_gen;
	link_node(dev, kernel);

	const bootsec = mknode("bootsec", false);
	nodes[bootsec].gdsk = &bootsec_gen;
	link_node(dev, bootsec);

	const stage2 = mknode("stage2", false);
	nodes[stage2].gdsk = &stage2_gen;
	link_node(dev, stage2);

	// /dev/fb: packed 32-bit pixels, routed to the caller's window or screen.
	const fbdev = mknode("fb", false);
	nodes[fbdev].gdsk = &fb_read;
	nodes[fbdev].wdsk = &fb_write;
	link_node(dev, fbdev);

	const fbshow = mknode("fbpresent", false);
	nodes[fbshow].wdsk = &fb_present_write;
	link_node(dev, fbshow);

	const kbd = mknode("kbd", false);
	nodes[kbd].gdsk = &kbd_read;
	link_node(dev, kbd);

	const mousefile = mknode("mouse", false);
	nodes[mousefile].gdsk = &mouse_read;
	link_node(dev, mousefile);

	// /dev/win: read size, write a name to request a window, offset 1 to
	// fill the screen or give it back.
	const winfile = mknode("win", false);
	nodes[winfile].gdsk = &win_read;
	nodes[winfile].wdsk = &win_write;
	link_node(dev, winfile);

	// Generic channels for the compositor; desktop policy stays in userspace.
	const sessionout = mknode("sessionout", false);
	nodes[sessionout].gdsk = &session::out_read;
	link_node(dev, sessionout);

	const gfxframe = mknode("gfxframe", false);
	nodes[gfxframe].gdsk = &gfx::frame_read;
	link_node(dev, gfxframe);

	const gfxreq = mknode("gfxreq", false);
	nodes[gfxreq].gdsk = &gfx::req_read;
	link_node(dev, gfxreq);

	const gfxreply = mknode("gfxreply", false);
	nodes[gfxreply].wdsk = &gfx::reply_write;
	link_node(dev, gfxreply);

	const flip = mknode("flip", false);
	nodes[flip].gdsk = &gfx::flip_read;
	nodes[flip].wdsk = &gfx::flip_write;
	link_node(dev, flip);

	const sessionfocus = mknode("sessionfocus", false);
	nodes[sessionfocus].wdsk = &session_focus_write;
	link_node(dev, sessionfocus);

	const fbconsole = mknode("fbconsole", false);
	nodes[fbconsole].wdsk = &fb_console_write;
	link_node(dev, fbconsole);

	const sessionspawn = mknode("sessionspawn", false);
	nodes[sessionspawn].wdsk = &session_spawn_write;
	link_node(dev, sessionspawn);

	const weave = mknode("weave", false);
	nodes[weave].wdsk = &weave_write;
	link_node(dev, weave);

	const dockctl = mknode("dockctl", false);
	nodes[dockctl].wdsk = &dock_write;
	link_node(dev, dockctl);

	const gfxdims = mknode("gfxdims", false);
	nodes[gfxdims].wdsk = &gfx_dims_write;
	link_node(dev, gfxdims);

	const sessionfresh = mknode("sessionfresh", false);
	nodes[sessionfresh].wdsk = &session_fresh_write;
	link_node(dev, sessionfresh);

	const sessionexit = mknode("sessionexit", false);
	nodes[sessionexit].gdsk = &session::exit_read;
	link_node(dev, sessionexit);

	const sessionbind = mknode("sessionbind", false);
	nodes[sessionbind].wdsk = &session::bind;
	link_node(dev, sessionbind);

	// /dev/speaker: writing a tune blocks until it finishes.
	const spk = mknode("speaker", false);
	nodes[spk].wdsk = &speaker_write;
	link_node(dev, spk);

	// /dev/audio: PCM in the format set through /dev/audioctl.
	const audio = mknode("audio", false);
	nodes[audio].wdsk = &sound::audio_write;
	link_node(dev, audio);

	// /dev/dsp: Linux-compatible alias for /dev/audio (PCM playback).
	const dsp = mknode("dsp", false);
	nodes[dsp].wdsk = &sound::audio_write;
	link_node(dev, dsp);

	// /dev/fb0: framebuffer device for X11 and graphics programs.
	if (config_build::x11_enabled) {
		const fb0 = mknode("fb0", false);
		nodes[fb0].gdsk = &fb::dev_read;
		nodes[fb0].wdsk = &fb::dev_write;
		nodes[fb0].gen = null;
		link_node(dev, fb0);

		// /dev/dri/card0: DRI device node (stub for X11 DRI).
		const dri = mknode("dri", true);
		link_node(dev, dri);
		const card0 = mknode("card0", false);
		nodes[card0].wdsk = &sound::audio_write;
		link_node(dri, card0);
	};

	// /dev/audioctl: "rate channels bits" or "stop".
	const actl = mknode("audioctl", false);
	nodes[actl].gdsk = &sound::audioctl_read;
	nodes[actl].wdsk = &sound::audioctl_write;
	link_node(dev, actl);

	// /dev/netcfg: "ip mask gw dns"; /dev/netinfo: full status text.
	const netcfg = mknode("netcfg", false);
	nodes[netcfg].gdsk = &net::cfg_read;
	nodes[netcfg].wdsk = &net::cfg_write;
	link_node(dev, netcfg);

	const netinfo = mknode("netinfo", false);
	nodes[netinfo].gdsk = &net::netinfo_read;
	link_node(dev, netinfo);

	// /dev/cfg: boot configuration as key=value lines; write to change.
	const cfg = mknode("cfg", false);
	nodes[cfg].gdsk = &sys::config_read;
	nodes[cfg].wdsk = &sys::config_write;
	link_node(dev, cfg);

	const version = mknode("version", false);
	nodes[version].gen = &gen_version;
	link_node(proc, version);
	const cmdline = mknode("cmdline", false);
	nodes[cmdline].gen = &gen_cmdline;
	link_node(proc, cmdline);

	const uptime = mknode("uptime", false);
	nodes[uptime].gen = &gen_uptime;
	link_node(proc, uptime);
	const date = mknode("date", false);
	nodes[date].gen = &gen_date;
	link_node(proc, date);

	const millisfile = mknode("millis", false);
	nodes[millisfile].gen = &gen_millis;
	link_node(proc, millisfile);

	const fbgeom = mknode("fb", false);
	nodes[fbgeom].gen = &gen_fbgeom;
	link_node(proc, fbgeom);

	const memfile = mknode("mem", false);
	nodes[memfile].gen = &gen_mem;
	link_node(proc, memfile);

	const threads = mknode("threads", false);
	nodes[threads].gen = &gen_threads;
	link_node(proc, threads);
	const cpuinfo = mknode("cpuinfo", false);
	nodes[cpuinfo].gen = &gen_cpuinfo;
	link_node(proc, cpuinfo);

	const self = mknode("self", false);
	nodes[self].gen = &gen_self;
	link_node(proc, self);

	const sessions = mknode("sessions", false);
	nodes[sessions].gen = &gen_sessions;
	link_node(proc, sessions);

	const files = mknode("files", false);
	nodes[files].gen = &gen_files;
	link_node(proc, files);

	const diskstat = mknode("disk", false);
	nodes[diskstat].gen = &gen_disk;
	link_node(proc, diskstat);

	const audiostat = mknode("audio", false);
	nodes[audiostat].gen = &sound::audio_status;
	link_node(proc, audiostat);

	dmount();
	nss[0].root = root;
	nss[0].cwd = root;
	sched::reap_hook = &ns_reap;
};

export fn cur() *ns = {
	const id = sched::running(): size;
	if (id >= MAXNS) {
		return &nss[0];
	};
	return &nss[id];
};

// New namespace: shared /dev and /proc, private writable /tmp.
fn ns_root_make() size = {
	const r = mknode("/", true);
	link_node(r, devroot);
	link_node(r, procroot);
	link_node(r, usrroot);
	link_node(r, binroot);
	link_node(r, dockroot);
	link_node(r, mknode("tmp", true));
	return r;
};

export fn ns_install(id: size, fresh: bool) void = {
	if (id >= MAXNS) {
		return;
	};
	const base = if (fresh) ns_root_make() else root;
	// A shared-tree child inherits cwd; a private tree starts at its root.
	const parent = cur();
	const start = if (fresh || parent.root != root) base else parent.cwd;
	nss[id] = ns {
		root = base,
		cwd = start,
		inuse = [false...],
		hnode = [0...],
		owned = fresh,
		mount_used = [false...],
		mount_parent = [0...],
		mount_child = [0...],
	};
};

// Free private nodes only. Binds are shared trees and must outlive the process.
fn bound(id: size) bool = {
	return id == devroot || id == procroot || id == usrroot
		|| id == binroot || id == dockroot || nodes[id].alias != 0;
};

export fn ns_reap(id: size) void = {
	sound::audio_release(id);
	dock_release(id);
	if (id >= MAXNS) {
		return;
	};
	weave_release_all(&nss[id]);
	if (!nss[id].owned) {
		return;
	};
	const r = nss[id].root;
	const nd = &nodes[r];
	for (let i = 0z; i < nd.nchild; i += 1) {
		const c = nd.children[i];
		if (!bound(c)) {
			free_tree(c);
		};
	};
	free_node(r);
	nss[id] = ns {
		root = 0,
		cwd = 0,
		inuse = [false...],
		hnode = [0...],
		owned = false,
		mount_used = [false...],
		mount_parent = [0...],
		mount_child = [0...],
	};
};

fn name_eq(a: str, b: []u8) bool = {
	const ab = *(&a: *[]u8);
	if (len(ab) != len(b)) {
		return false;
	};
	for (let i = 0z; i < len(b); i += 1) {
		if (ab[i] != b[i]) {
			return false;
		};
	};
	return true;
};

fn find(parent: size, name: []u8) size = {
	if (parent >= MAXNODE) {
		bad_node(parent);
		return NOCHILD;
	};
	const nd = &nodes[parent];
	if (!nd.isdir) {
		return NOCHILD;
	};
	for (let i = 0z; i < nd.nchild; i += 1) {
		const c = nd.children[i];
		if (name_eq(nodename(c), name)) {
			return if (nodes[c].alias != 0) nodes[c].alias else c;
		};
	};
	return NOCHILD;
};

fn unlink_node(id: size) void = {
	for (let p = 0z; p < nnodes; p += 1) {
		const nd = &nodes[p];
		if (!nd.isdir) {
			continue;
		};
		for (let i = 0z; i < nd.nchild; i += 1) {
			if (nd.children[i] == id) {
				for (let j = i; j + 1 < nd.nchild; j += 1) {
					nd.children[j] = nd.children[j + 1];
				};
				nd.nchild -= 1;
				return;
			};
		};
	};
};

fn listdir(id: size) []u8 = {
	let n = 0z;
	if (id >= MAXNODE) {
		bad_node(id);
		let empty: []u8 = [];
		return empty;
	};
	const nd = &nodes[id];
	for (let i = 0z; i < nd.nchild; i += 1) {
		n += put_str(scratch[n..], nodename(nd.children[i]));
		scratch[n] = '\n': u8;
		n += 1;
	};
	return scratch[..n];
};

export fn list_path(path: str) []u8 = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		let empty: []u8 = [];
		return empty;
	};
	return listdir(id);
};

def PATHMAX: size = 512;
def MAXSEG: size = 32;

let pathbuf: [PATHMAX]u8 = [0...];
let joinbuf: [PATHMAX]u8 = [0...];
let normbuf: [PATHMAX]u8 = [0...];
// Scratch for following a link: two path buffers so a following pass never
// overwrites the path it is still reading, and one for the target words.
let linkpath: [1024]u8 = [0...];
let linktgt: [256]u8 = [0...];

// Parent lookup scans the tree; paths are asked for rarely.
export fn path_of(id: size) str = {
	if (id >= MAXNODE) {
		return "/";
	};
	let chain: [MAXSEG]size = [0...];
	let n = 0z;
	let cur = id;
	for (let i = 0z; i < MAXSEG; i += 1) {
		chain[n] = cur;
		n += 1;
		if (cur == root) {
			break;
		};
		const p = dfind_parent(cur);
		if (p == NOCHILD) {
			break;
		};
		cur = p;
	};
	let out = 0z;
	pathbuf[0] = ('/': u8);
	out = 1;
	for (let i = n; i > 0; i -= 1) {
		const c = chain[i - 1];
		if (c == root) {
			continue;
		};
		const nd = &nodes[c];
		for (let j = 0z; j < nd.nlen && out + 1 < PATHMAX; j += 1) {
			pathbuf[out] = nd.nam[j];
			out += 1;
		};
		pathbuf[out] = ('/': u8);
		out += 1;
	};
	if (out > 1) {
		out -= 1;
	};
	return *(&pathbuf[..out]: *str);
};

fn normalize(src: []u8) str = {
	normbuf[0] = ('/': u8);
	let n = 1z;
	let seg: [MAXSEG]size = [0...];
	let nseg = 0z;
	let i = 0z;
	if (len(src) > 0 && src[0] == ('/': u8)) {
		i = 1;
	};
	for (true) {
		if (i >= len(src)) {
			break;
		};
		const start = i;
		for (i < len(src) && src[i] != ('/': u8)) {
			i += 1;
		};
		const seglen = i - start;
		for (i < len(src) && src[i] == ('/': u8)) {
			i += 1;
		};
		if (seglen == 0) {
			continue;
		};
		if (seglen == 1 && src[start] == ('.': u8)) {
			continue;
		};
		if (seglen == 2 && src[start] == ('.': u8) && src[start + 1] == ('.': u8)) {
			if (nseg > 0) {
				nseg -= 1;
				n = seg[nseg];
				if (n > 1) {
					n -= 1;
				};
			};
			continue;
		};
		if (nseg >= MAXSEG || n + seglen + 1 > PATHMAX) {
			break;
		};
		seg[nseg] = n;
		nseg += 1;
		for (let j = 0z; j < seglen; j += 1) {
			normbuf[n] = src[start + j];
			n += 1;
		};
		normbuf[n] = ('/': u8);
		n += 1;
	};
	if (n > 1 && normbuf[n - 1] == ('/': u8)) {
		n -= 1;
	};
	return *(&normbuf[..n]: *str);
};

fn resolve(path: []u8) str = {
	if (len(path) > 0 && path[0] == ('/': u8)) {
		return normalize(path);
	};
	const here = path_of(cur().cwd);
	const hb = *(&here: *[]u8);
	let n = 0z;
	for (let i = 0z; i < len(hb) && n + 1 < PATHMAX; i += 1) {
		joinbuf[n] = hb[i];
		n += 1;
	};
	if (n > 0 && joinbuf[n - 1] != ('/': u8) && n + 1 < PATHMAX) {
		joinbuf[n] = ('/': u8);
		n += 1;
	};
	for (let i = 0z; i < len(path) && n < PATHMAX; i += 1) {
		joinbuf[n] = path[i];
		n += 1;
	};
	return normalize(joinbuf[..n]);
};

fn lookup(path: []u8) size = {
	const p = resolve(path);
	return lookup_abs(*(&p: *[]u8));
};

// Absolute variant: never resolve a path that points into the scratch buffer.
// A link component restarts the walk at its target, relative to the
// directory the link sits in, with the rest of the path behind it.
fn lookup_abs(path: []u8) size = {
	let pth = path;
	for (let depth = 0z; depth < 9; depth += 1) {
		let id = cur().root;
		let start = 0z;
		let followed = false;
		for (let i = 0z; i <= len(pth); i += 1) {
			if (i == len(pth) || pth[i] == ('/': u8)) {
				if (i > start) {
					id = find(id, pth[start..i]);
					if (id == NOCHILD) {
						return NOCHILD;
					};
					if (nodes[id].islink) {
						const base = (depth % 2) * 512;
						const tn = read_node(id, linktgt[..]);
						let n = 0z;
						if (tn == 0 || linktgt[0] != ('/': u8)) {
							for (let j = 0z; j < start && n < 512; j += 1) {
								linkpath[base + n] = pth[j];
								n += 1;
							};
						};
						for (let j = 0z; j < tn && n < 512; j += 1) {
							linkpath[base + n] = linktgt[j];
							n += 1;
						};
						for (let j = i; j < len(pth) && n < 512; j += 1) {
							linkpath[base + n] = pth[j];
							n += 1;
						};
						pth = linkpath[base..base + n];
						followed = true;
						break;
					};
				};
				start = i + 1;
			};
		};
		if (!followed) {
			return id;
		};
	};
	return NOCHILD;
};

export fn samefile(a: str, b: str) bool = {
	const id = lookup(*(&a: *[]u8));
	return id != NOCHILD && id == lookup(*(&b: *[]u8));
};

export fn chdir(path: str) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD || !nodes[id].isdir) {
		return false;
	};
	cur().cwd = id;
	return true;
};

export fn cwd() str = {
	return path_of(cur().cwd);
};

fn copy_in(dst: uintptr, src: []u8, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		*((dst + i): *u8) = src[i];
	};
};

fn copy_out(dst: []u8, src: uintptr, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		dst[i] = *((src + i): *u8);
	};
};

fn copy_bytes(dst: []u8, src: []u8, n: size) void = {
	for (let i = 0z; i < n; i += 1) {
		dst[i] = src[i];
	};
};

fn read_node(id: size, dest: []u8) size = {
	const nd = &nodes[id];
	if (nd.isdir) {
		const l = listdir(id);
		let n = len(l);
		if (n > len(dest)) {
			n = len(dest);
		};
		copy_bytes(dest, l, n);
		return n;
	};
	if (nd.writable) {
		let n = nd.wlen;
		if (n > len(dest)) {
			n = len(dest);
		};
		copy_out(dest, nd.wbuf, n);
		return n;
	};
	match (nd.gdsk) {
	case let g: *fn(buf: []u8, off: u64, n: size) size =>
		return g(dest, 0, len(dest));
	case null => void;
	};
	match (nd.gen) {
	case let g: *fn(buf: []u8) size =>
		return g(dest);
	case null => void;
	};
	let n = len(nd.content);
	if (n > len(dest)) {
		n = len(dest);
	};
	copy_bytes(dest, nd.content, n);
	return n;
};

export fn read(path: str, dest: []u8) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return 0;
	};
	return read_node(id, dest);
};

export fn read_at(path: str, off: u64, dest: []u8) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return 0;
	};
	return read_at_node(id, off, dest);
};

// Read from an already-resolved node id (no path lookup). Used by fd-backed
// reads, which hold a node id rather than a path.
export fn read_at_node(id: size, off: u64, dest: []u8) size = {
	if (id == NOCHILD || id >= MAXNODE) {
		return 0;
	};
	const nd = &nodes[id];
	match (nd.gdsk) {
	case let g: *fn(buf: []u8, off: u64, n: size) size =>
		return g(dest, off, len(dest));
	case null => void;
	};
	// Whole files copy straight from their node buffer at any size.
	if (!nd.isdir && !nd.writable && nd.gen == null) {
		const all = len(nd.content);
		if (off >= (all: u64)) {
			return 0;
		};
		let n = all - (off: size);
		if (n > len(dest)) {
			n = len(dest);
		};
		copy_bytes(dest, nd.content[(off: size)..], n);
		return n;
	};
	// Avoid the BUFSZ cap: copy writable files from their node buffer.
	if (!nd.isdir && nd.writable) {
		const held = nd.wlen;
		if (off >= (held: u64)) {
			return 0;
		};
		let n = held - (off: size);
		if (n > len(dest)) {
			n = len(dest);
		};
		copy_out(dest, nd.wbuf + (off: size), n);
		return n;
	};
	const whole = read_node(id, filebuf[..]);
	if (off >= (whole: u64)) {
		return 0;
	};
	let n = whole - (off: size);
	if (n > len(dest)) {
		n = len(dest);
	};
	copy_bytes(dest, filebuf[(off: size)..], n);
	return n;
};

export type filestat = struct {
	length: u64,
	isdir: bool,
	mtime: u64,
	mode: u32,
};

export fn stat(path: str, out: *filestat) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return false;
	};
	return stat_node(id, out);
};

// Stat an already-resolved node id (no path lookup).
export fn stat_node(id: size, out: *filestat) bool = {
	if (id == NOCHILD || id >= MAXNODE) {
		return false;
	};
	const nd = &nodes[id];
	out.isdir = nd.isdir;
	out.mtime = nd.mtime: u64;
	out.mode = (nd.mode: u32) | ((nd.owner: u32) << 12);
	out.length = 0;
	if (!nd.isdir) {
		if (nd.writable) {
			out.length = nd.wlen: u64;
		} else if (nd.gdsk == null && nd.gen == null) {
			if (len(nd.content) > 0) {
				out.length = len(nd.content): u64;
			} else {
				out.length = nd.fsize;
			};
		};
	};
	return true;
};

export fn id_of(path: str) size = {
	return lookup(*(&path: *[]u8));
};

// Resolve an already-known node id (no path lookup).
export fn id_of_node(id: size) size = {
	if (id == NOCHILD || id >= MAXNODE) {
		return NOCHILD;
	};
	return id;
};

// List an already-resolved directory node id (no path lookup).
export fn list_node(id: size) []u8 = {
	if (id == NOCHILD || id >= MAXNODE) {
		let empty: []u8 = [];
		return empty;
	};
	return listdir(id);
};

export fn cat(path: str) []u8 = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return filebuf[..0];
	};
	const n = read_node(id, filebuf[..]);
	return filebuf[..n];
};

export fn exists(path: str) bool = {
	return lookup(*(&path: *[]u8)) != NOCHILD;
};

export fn write_file(path: str, data: []u8) size = {
	const p = *(&path: *[]u8);
	let id = lookup(p);
	if (id == NOCHILD) {
		// Plain writes create missing files.
		if (!create(path, false)) {
			return 0;
		};
		id = lookup(p);
		if (id == NOCHILD) {
			return 0;
		};
	};
	const nd = &nodes[id];
	match (nd.wdev) {
	case let f: *fn(buf: []u8) size =>
		return f(data);
	case null => void;
	};
	match (nd.wdsk) {
	case let f: *fn(data: []u8, off: u64) size =>
		return f(data, 0);
	case null => void;
	};
	if (!nd.writable) {
		return 0;
	};
	if (!wreserve(nd, len(data))) {
		return 0;
	};
	copy_in(nd.wbuf, data, len(data));
	// Truncate any longer previous version.
	nd.wlen = len(data);
	nd.mtime = now_unix();
	if (nd.disk) {
		_ = dstore(id);
	};
	return len(data);
};

export fn write_at(path: str, data: []u8, off: u64) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return 0;
	};
	return write_at_node(id, data, off);
};

// Write to an already-resolved node id (no path lookup). Used by fd-backed
// writes, which hold a node id rather than a path.
export fn write_at_node(id: size, data: []u8, off: u64) size = {
	if (id == NOCHILD || id >= MAXNODE) {
		return 0;
	};
	const nd = &nodes[id];
	match (nd.wdsk) {
	case let f: *fn(data: []u8, off: u64) size =>
		return f(data, off);
	case null => void;
	};
	if (!nd.writable) {
		return 0;
	};
	let n = len(data);
	if (n == 0) {
		return 0;
	};
	const end = off + (n: u64);
	if (end > 0x7FFFFFFFu64) {
		return 0;
	};
	if (!wreserve(nd, end: size)) {
		return 0;
	};
	if (off > (nd.wlen: u64)) {
		for (let i = nd.wlen: u64; i < off; i += 1) {
			*((nd.wbuf + (i: uintptr)): *u8) = 0;
		};
	};
	for (let i = 0z; i < n; i += 1) {
		*((nd.wbuf + (off + (i: u64)): uintptr): *u8) = data[i];
	};
	if (end > (nd.wlen: u64)) {
		nd.wlen = end: size;
	};
	nd.mtime = now_unix();
	if (nd.disk) {
		_ = dstore(id);
	};
	return n;
};

export fn append_at(path: str, data: []u8, off: u64) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return 0;
	};
	const nd = &nodes[id];
	match (nd.wdsk) {
	case let f: *fn(data: []u8, off: u64) size =>
		return f(data, off);
	case null => void;
	};
	if (!nd.writable) {
		return 0;
	};
	const end = off + (len(data): u64);
	if (!wreserve(nd, end: size)) {
		return 0;
	};
	for (let i = 0z; i < len(data); i += 1) {
		*((nd.wbuf + (off + (i: u64)): uintptr): *u8) = data[i];
	};
	if (end > (nd.wlen: u64)) {
		nd.wlen = end: size;
	nd.mtime = now_unix();
	};
	if (nd.disk) {
		_ = dstore(id);
	};
	return len(data);
};

export fn append_file(path: str, data: []u8) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return write_file(path, data);
	};
	return append_at(path, data, (nodes[id].wlen: u64));
};

export fn create(path: str, isdir: bool) bool = {
	// Make the path absolute before taking its last element.
	const p = resolve(*(&path: *[]u8));
	const pb = *(&p: *[]u8);
	// Trailing slash names a directory; /tmp/foo/ still names foo.
	let end = len(pb);
	if (end > 0 && pb[end - 1] == ('/': u8)) {
		end -= 1;
	};
	let slash = NOCHILD;
	for (let i = 0z; i < end; i += 1) {
		if (pb[i] == ('/': u8)) {
			slash = i;
		};
	};
	// Reject paths that resolve to the root.
	if (slash == NOCHILD || slash + 1 >= end) {
		return false;
	};
	const base = pb[slash + 1..end];
	if (len(base) > 31) {
		return false;
	};
	const pid = lookup_abs(pb[..slash]);
	if (pid == NOCHILD || !nodes[pid].isdir) {
		return false;
	};
	if (nodes[pid].nchild >= MAXCHILD || nnodes >= MAXNODE) {
		return false;
	};
	if (find(pid, base) != NOCHILD) {
		return false;
	};
	const child = mknode(*(&base: *str), isdir);
	nodes[child].writable = !isdir;
	link_node(pid, child);
	nodes[pid].mtime = now_unix();
	if (nodes[pid].disk) {
		nodes[child].disk = true;
		if (isdir) {
			nodes[child].dblock = dalloc();
			_ = dsave_dir(child);
		};
		// Log the empty old entry; recovery works either way.
		let oldent: [DENTSZ]u8 = [0...];
		let newent: [DENTSZ]u8 = [0...];
		entry_from_node(newent[..], 0, child);
		const idx = nodes[pid].nchild - 1;
		const gen = nodes[pid].dgen + 1;
		log_set(gen, nodes[pid].dblock, idx, oldent[..], newent[..], idx, idx + 1);
		if (!dsave_dir_gen(pid, gen)) {
			return false;
		};
		log_done(gen + 1);
	};
	return true;
};

// A link stores its target words in the node's buffer, like a small file,
// and the walk in lookup_abs follows it. On disk it is just another node
// whose entry type says so.
export fn symlink(target: str, path: str) bool = {
	const tb = *(&target: *[]u8);
	if (len(tb) == 0 || len(tb) > 255) {
		return false;
	};
	const p = resolve(*(&path: *[]u8));
	const pb = *(&p: *[]u8);
	let end = len(pb);
	if (end > 0 && pb[end - 1] == ('/': u8)) {
		end -= 1;
	};
	let slash = NOCHILD;
	for (let i = 0z; i < end; i += 1) {
		if (pb[i] == ('/': u8)) {
			slash = i;
		};
	};
	if (slash == NOCHILD || slash + 1 >= end) {
		return false;
	};
	const base = pb[slash + 1..end];
	if (len(base) > 31) {
		return false;
	};
	const pid = lookup_abs(pb[..slash]);
	if (pid == NOCHILD || !nodes[pid].isdir) {
		return false;
	};
	if (nodes[pid].nchild >= MAXCHILD || nnodes >= MAXNODE) {
		return false;
	};
	if (find(pid, base) != NOCHILD) {
		return false;
	};
	const child = mknode(*(&base: *str), false);
	nodes[child].islink = true;
	nodes[child].writable = true;
	if (!wreserve(&nodes[child], len(tb))) {
		return false;
	};
	copy_in(nodes[child].wbuf, tb, len(tb));
	nodes[child].wlen = len(tb);
	link_node(pid, child);
	nodes[pid].mtime = now_unix();
	if (nodes[pid].disk) {
		nodes[child].disk = true;
		if (!dstore(child)) {
			return false;
		};
	};
	return true;
};

// Rewrites the parent directory block so a mode or owner change reaches
// the disk. In-memory trees simply keep the new values.
fn save_meta(id: size) void = {
	const parent = dfind_parent(id);
	if (parent != NOCHILD && nodes[parent].disk) {
		_ = dsave_dir(parent);
	};
};

export fn chmod(path: str, mode: u32) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return false;
	};
	nodes[id].mode = ((nodes[id].mode & 0xF000) | (mode & 0xFFF)): u16;
	save_meta(id);
	return true;
};

export fn chown(path: str, uid: u8) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return false;
	};
	nodes[id].owner = uid & 15;
	save_meta(id);
	return true;
};

export fn remove(path: str) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD || id == cur().root) {
		return false;
	};
	// A process's current directory cannot be removed.
	if (id == cur().cwd) {
		return false;
	};
	if (nodes[id].isdir && nodes[id].nchild > 0) {
		return false;
	};
	const parent = dfind_parent(id);
	const wasdisk = nodes[id].disk;
	let oldent: [DENTSZ]u8 = [0...];
	let idx = NOCHILD;
	let oldcnt = 0z;
	if (wasdisk && parent != NOCHILD) {
		idx = dfind_index(parent, id);
		oldcnt = nodes[parent].nchild;
		if (idx != NOCHILD) {
			entry_from_node(oldent[..], 0, id);
		};
	};
	if (parent != NOCHILD) {
		nodes[parent].mtime = now_unix();
	};
	unlink_node(id);
	free_node(id);
	if (wasdisk && parent != NOCHILD && idx != NOCHILD) {
		let newent: [DENTSZ]u8 = [0...];
		const gen = nodes[parent].dgen + 1;
		log_set(gen, nodes[parent].dblock, idx, oldent[..], newent[..],
			oldcnt, oldcnt - 1);
		if (!dsave_dir_gen(parent, gen)) {
			return false;
		};
		log_done(gen + 1);
	};
	return true;
};

// Rename a path from old to new. Both must already exist (new replaces old).
export fn rename(oldpath: str, newpath: str) bool = {
	const oldid = lookup(*(&oldpath: *[]u8));
	if (oldid == NOCHILD) {
		return false;
	};
	const np = resolve(*(&newpath: *[]u8));
	const npb = *(&np: *[]u8);
	let end = len(npb);
	if (end > 0 && npb[end - 1] == ('/': u8)) {
		end -= 1;
	};
	let slash = NOCHILD;
	for (let i = 0z; i < end; i += 1) {
		if (npb[i] == ('/': u8)) {
			slash = i;
		};
	};
	if (slash == NOCHILD || slash + 1 >= end) {
		return false;
	};
	const base = npb[slash + 1..end];
	// Update the node's stored name to the new basename so directory entries
	// (built from nodes[child].nam) reflect the rename.
	if (oldid != NOCHILD && len(base) <= 32) {
		const nd = &nodes[oldid];
		nd.nlen = len(base);
		for (let i = 0z; i < len(base); i += 1) {
			nd.nam[i] = base[i];
		};
	};
	const pid = lookup_abs(npb[..slash]);
	if (pid == NOCHILD || !nodes[pid].isdir) {
		return false;
	};
	// Unlink existing target if any.
	const targetid = find(pid, base);
	if (targetid != NOCHILD && targetid != oldid) {
		if (nodes[targetid].isdir && nodes[targetid].nchild > 0) {
			return false;
		};
		unlink_node(targetid);
		free_node(targetid);
	};
	// Remove old directory entry.
	const oldparent = dfind_parent(oldid);
	let oldidx = NOCHILD;
	let oldent: [DENTSZ]u8 = [0...];
	let oldcnt = 0z;
	if (oldparent != NOCHILD) {
		oldidx = dfind_index(oldparent, oldid);
		oldcnt = nodes[oldparent].nchild;
		if (oldidx != NOCHILD) {
			entry_from_node(oldent[..], 0, oldid);
		};
	};
	unlink_node(oldid);
	// Add new entry.
	link_node(pid, oldid);
	nodes[pid].mtime = now_unix();
	nodes[oldparent].mtime = now_unix();
	if (nodes[pid].disk && nodes[oldparent].disk) {
		let newent: [DENTSZ]u8 = [0...];
		entry_from_node(newent[..], 0, oldid);
		const gen = nodes[pid].dgen + 1;
		log_set(gen, nodes[pid].dblock, oldidx, oldent[..], newent[..],
			oldcnt, nodes[pid].nchild);
		if (!dsave_dir_gen(pid, gen)) {
			return false;
		};
		log_done(gen + 1);
	};
	return true;
};

// Read the target of a symbolic link.
export fn readlink(path: str, buf: []u8) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD || !nodes[id].islink) {
		return 0;
	};
	let n = len(nodes[id].content);
	if (n > len(buf)) {
		n = len(buf);
	};
	for (let i = 0z; i < n; i += 1) {
		buf[i] = nodes[id].content[i];
	};
	return n;
};

// Create a hard link.
export fn link(oldpath: str, newpath: str) bool = {
	const oldid = lookup(*(&oldpath: *[]u8));
	if (oldid == NOCHILD) {
		return false;
	};
	const np = resolve(*(&newpath: *[]u8));
	const npb = *(&np: *[]u8);
	let end = len(npb);
	if (end > 0 && npb[end - 1] == ('/': u8)) {
		end -= 1;
	};
	let slash = NOCHILD;
	for (let i = 0z; i < end; i += 1) {
		if (npb[i] == ('/': u8)) {
			slash = i;
		};
	};
	if (slash == NOCHILD || slash + 1 >= end) {
		return false;
	};
	const base = npb[slash + 1..end];
	const pid = lookup_abs(npb[..slash]);
	if (pid == NOCHILD || !nodes[pid].isdir) {
		return false;
	};
	if (find(pid, base) != NOCHILD) {
		return false;
	};
	link_node(pid, oldid);
	nodes[pid].mtime = now_unix();
	return true;
};

// Truncate a file to a given length.
export fn truncate(path: str, newlen: u64) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD || nodes[id].isdir) {
		return false;
	};
	if (newlen > nodes[id].fsize) {
		// Extend: zero-fill the gap.
		const old = nodes[id].fsize;
		if (!wreserve(&nodes[id], newlen: size)) {
			return false;
		};
		wzero(nodes[id].wbuf + old: uintptr, (newlen - old): size);
		nodes[id].wlen = newlen: size;
		nodes[id].fsize = newlen;
	} else if (newlen < nodes[id].fsize) {
		nodes[id].fsize = newlen;
		if (nodes[id].wlen > newlen: size) {
			nodes[id].wlen = newlen: size;
		};
	};
	nodes[id].mtime = now_unix();
	save_meta(id);
	return true;
};

// Truncate an open file by node id.
export fn truncate_node(id: size, newlen: u64) bool = {
	if (id == NOCHILD || id >= MAXNODE || nodes[id].isdir) {
		return false;
	};
	if (newlen > nodes[id].fsize) {
		const old = nodes[id].fsize;
		if (!wreserve(&nodes[id], newlen: size)) {
			return false;
		};
		wzero(nodes[id].wbuf + old: uintptr, (newlen - old): size);
		nodes[id].wlen = newlen: size;
		nodes[id].fsize = newlen;
	} else if (newlen < nodes[id].fsize) {
		nodes[id].fsize = newlen;
		if (nodes[id].wlen > newlen: size) {
			nodes[id].wlen = newlen: size;
		};
	};
	nodes[id].mtime = now_unix();
	save_meta(id);
	return true;
};

// Change mode of an open file by node id.
export fn fchmod_node(id: size, mode: u32) bool = {
	if (id == NOCHILD || id >= MAXNODE) {
		return false;
	};
	nodes[id].mode = (mode & 4095): u16;
	save_meta(id);
	return true;
};

// Change owner of an open file by node id.
export fn fchown_node(id: size, uid: u8) bool = {
	if (id == NOCHILD || id >= MAXNODE) {
		return false;
	};
	nodes[id].owner = (uid & 15): u8;
	save_meta(id);
	return true;
};

// Set file timestamps.
export fn utimens(path: str, atime: u64, mtime: u64) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return false;
	};
	nodes[id].mtime = mtime: u32;
	save_meta(id);
	return true;
};
