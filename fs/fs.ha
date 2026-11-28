use architecture;
use block;
use console;
use fb;
use session;
use gfx;
use mem;
use paging;
use rt;
use sched;
use sound;
use sys;
use user;

// /usr/include alone holds a compiler header set and the C library's, so a
// directory has to be allowed to hold them. These are sized for that tree;
// a node costs roughly 200 bytes plus its children array.
def MAXNODE: size = 512;
def MAXHANDLE: size = 16;
def MAXCHILD: size = 64;
// One namespace per thread slot. A program started above this many threads
// would otherwise share the shell's namespace and its current directory.
def MAXNS: size = 16;
// A namespace can hold a few grafts of its own. They are removed when the
// process leaves, but the trees they point at are never owned by the namespace.
def MAXMOUNT: size = 8;
// Services posted to /dock. A post is an alias, not a copy of the server's tree.
def MAXDOCK: size = 8;
// A directory listing is the largest thing still gathered into a fixed buffer,
// and a full one of these node names is a little over 2 KiB.
def BUFSZ: size = 4096;
def NOCHILD: size = ~0z;
// No drawing window, as the window manager answers a program that has none.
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
	// A written file's bytes, allocated when it is first written and grown
	// as it fills. A fixed buffer in every node would cap every file at the
	// same small size, and a linker writing an executable needs more room
	// than that.
	wbuf: uintptr,
	wcap: size,
	disk: bool,
	dblock: u32,
	dlen: u32,
	// Generation of this directory's last good on-disk block.
	dgen: u32,
	// A name that stands for another node. Walking through it carries on in
	// the target, while the name it was posted under stays the one people see.
	alias: size,
	// The size of a file whose bytes are not held here, such as a program
	// that really lives in the image folded into the kernel.
	fsize: u64,
};

export type ns = struct {
	root: size,
	// The directory a relative path is taken from. Every process has one of
	// its own, so two programs can be in different places at the same time
	// without arguing about it.
	cwd: size,
	inuse: [MAXHANDLE]bool,
	hnode: [MAXHANDLE]size,
	owned: bool,
	mount_used: [MAXMOUNT]bool,
	mount_parent: [MAXMOUNT]size,
	mount_child: [MAXMOUNT]size,
};

// Handles and node ids both come off the wire in some paths, so every index
// into hnode[] or nodes[] is checked here rather than at each use. A bad value
// is reported once so a caller turning it into a missing file does not turn
// into a wild pointer.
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
	dgen = 0, alias = 0, fsize = 0,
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

// The superblock sector carries two copies of its small header and one
// write-ahead log. A write records the directory entry it is about to change
// before it touches that directory, so an interrupted write can be rolled
// back or rolled forward from the log at the next mount.
def SBBACK: size = 32;
def SBLOG: size = 128;
def SBLOGEND: size = 240;
def DENTS: size = 11;
def DGEN: size = 464;
def DCRC: size = 468;
def LOGGEN: size = 0;
def LOGOP: size = 4;
def LOGPARENT: size = 8;
def LOGIDX: size = 12;
def LOGOLDC: size = 16;
def LOGNEWC: size = 20;
def LOGOLD: size = 24;
def LOGNEW: size = 66;
def LOGCRC: size = 108;
def LOGLEN: size = 112;
let sbgen: u32 = 1;
let sblog: [LOGLEN]u8 = [0...];
// A corrupt directory can point back at itself. The walk keeps a short list
// of blocks already visited so that mounting stops instead of recursing
// forever through the same block.
def DSEEN: size = 32;
let dseen: [DSEEN]u32 = [0...];
let dseenn: size = 0;

// Where the filesystem on the disk begins. A disk that has been installed
// on has a partition table at the front of it, and the installer leaves a
// record saying where the filesystem is; a disk that has not been installed
// on has the filesystem after the kernel, where the boot sector and the
// kernel itself will not reach it.
let sb_sect: u32 = 0;

// The first sector the filesystem is at on a disk that has not been
// installed on. It is the first megabyte boundary after the kernel image,
// which starts at 1 MiB. The boot sector goes at the front of the disk and
// the kernel goes at 2048, so the filesystem has to be past both of them,
// or installing Bunix would write over the files.
fn default_sect() u32 = {
	const end = rt::image_base() + rt::image_size();
	const aligned = (end + 0xFFFFF) & ~0xFFFFF;
	return (aligned / 512): u32;
};

// The record the installer leaves at the front of the disk.
def RECOFF: size = 0x180;

// The sector a block of the filesystem is at.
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
	nd.alias = 0;
	nd.fsize = 0;
	nused += 1;
	return id;
};

// Makes a file visible at a path that may name subdirectories, so a header
// like "sys/stat.h" lands under a real sys directory rather than as one node
// whose name happens to contain a slash.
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
					link(dir, child);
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

// Makes room for a written file to reach `need` bytes. Pages are the only
// thing the memory manager hands out, so the size rounds up to one.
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
	// An alias names a tree someone else owns: forget the name, never the
	// files behind it.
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

// Refuses a full parent rather than writing past the end of the child array,
// which is what used to take the kernel down at boot once /usr/include outgrew
// the per-directory limit.
fn link(parent: size, child: size) bool = {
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

fn gen_uptime(buf: []u8) size = {
	let n = put_num(buf, architecture::seconds());
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

// Milliseconds since boot, as a program that paces a game loop reads. This is
// the clock a drawing program asks for rather than counting its own frames, so
// it runs at the same speed on a fast machine and a slow one.
fn gen_millis(buf: []u8) size = {
	let n = put_num(buf, architecture::millis());
	buf[n] = '\n': u8;
	n += 1;
	return n;
};

// The screen the framebuffer file describes, so a program that draws can lay
// a frame out to fit it: width and height in pixels, as two numbers. A
// program with a drawing window of its own is told that window's picture,
// because that is the surface its writes to /dev/fb actually cover; a program
// drawing at the screen is told the screen.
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

// The kernel's tagged session records, one per line. Programs can get the same
// text through the SESSIONS syscall; this file is for people and shell pipes.
fn gen_sessions(buf: []u8) size = return sched::session_list(buf);

// The kernel's own image, as it was loaded. The machine reads it to put
// itself on a disk.
fn kernel_gen(buf: []u8, off: u64, n: size) size = {
	return rt::image(buf, off, n);
};

// The boot sector, which is folded into the kernel. The machine writes it
// to the front of a disk to make that disk startable.
fn bootsec_gen(buf: []u8, off: u64, n: size) size = {
	let got = 0z;
	for (got < n && off + (got: u64) < (len(user::bootsec): u64)) {
		buf[got] = user::bootsec[(off + (got: u64)): size];
		got += 1;
	};
	return got;
};

// The second stage of the boot, which the boot sector reads and jumps to.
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
	// Where the filesystem is, so that the installer can say so in the
	// record it leaves at the front of the disk, and the filesystem does
	// not have to be moved when Bunix is installed.
	n += put_str(buf[n..], "filesystem at ");
	n += put_num(buf[n..], sb_sect: u64);
	buf[n] = '\n': u8;
	n += 1;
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

// /dev/kbd, the keyboard as a stream of key edges for a program that draws
// rather than types. Each event is one 64-bit word: the scancode in the low
// byte, KEY_UP when the key was released, KEY_EXT when it was an extended
// scancode. A game holds several keys at once and has to see the moment one
// is let go, which the character queue cannot tell it.
//
// The file is a queue rather than a sequence of bytes, so where the read
// starts means nothing and the offset goes unheeded. Zero bytes come back
// when no edge is waiting: a program polls this between frames rather than
// blocking on it.
fn kbd_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	let got = 0z;
	for (got + 8 <= n) {
		const e = console::keyev();
		if (e == 0) {
			break;
		};
		// The event as the little-endian word a C program expects.
		for (let i = 0z; i < 8; i += 1) {
			buf[got + i] = ((e >> ((i * 8): u64)) & 0xFF): u8;
		};
		got += 8;
	};
	return got;
};

// /dev/mouse, the pointer as a program that draws rather than types reads it:
// one 64-bit word per event, movement in the low 16 bits and the next 16,
// both signed, and the buttons at byte 4. Where the read starts means nothing
// to a queue, so the offset goes unheeded, and no word comes back when the
// pointer has not moved: a game polls this between frames.
fn mouse_read(buf: []u8, off: u64, n: size) size = {
	_ = off;
	// Reading the file is what polls the PS/2 device now that the window
	// manager, rather than the scheduler, is the one looking at pointer
	// events.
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

// /dev/fb as the caller sees it. A program with a drawing window of its own
// writes frames there and they land in that window, sized to it; a program
// with no window, such as a test that fills the display with a pattern, still
// writes at the screen itself.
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

// /dev/win, a program's own drawing window as a file. Reading it gives the
// size of the picture the program draws into - zero by zero when it has no
// window, and a new number whenever the player has dragged the window to
// another size. Writing the program's name is what asks for a window in the
// first place; there is nothing else to ask for: a player who wants a bigger
// picture drags the window's edges until it covers as much of the screen as
// they like, and the program finds that out by reading this file again.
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
	// A third number names the shared surface behind the picture. Programs
	// that only care about size stop after the first two, as they always have.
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
	// The name, and with it the window itself. It is made for the calling
	// thread: the window is focused at once, so the program gets the keys and
	// the pointer, while its own output carries on going to the terminal it
	// was started in.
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

	// The manager is another process, so let the clock run while it draws
	// the window and answers with its size.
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

// /dev/fbconsole: a compositor writes zero when it takes the screen over, so
// the text console stops painting characters into the same pixels. Writing a
// one hands the screen back to the text console.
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

// The words of a control-file command. A newline ends a word just like a
// space, and empty words are skipped rather than handed to a lookup.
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

// Splits a destination into the directory to change and the name to give the
// graft. The returned name points into resolve()'s buffer, so it is only good
// until the next path is resolved.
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

// The alias under a parent, rather than the tree it points at. Unweaving has
// to take the name away, not the service behind it.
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

// /dev/weave: `weave src dst` grafts a tree into this namespace; `unweave dst`
// takes that graft back out. Both are aliases, so the original tree is never
// changed and never freed with the namespace that borrowed it.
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
		if (!link(parent, alias)) {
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

// Everything this namespace borrowed goes back before its private tree is
// freed. The alias nodes are its own; the trees behind them are not.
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

// /dev/dockctl: `post name path` publishes a directory under /dock;
// `withdraw name` takes it down. A post is a name, not a copy: changes the
// server makes to its tree show up through the dock immediately.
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
		if (!link(dockroot, alias)) {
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

// A service that leaves takes its posted names with it, so /dock never holds
// an alias to a tree whose owner is gone.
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

// /dev/speaker, the beeper as a file. A write is a tune: pairs of
// numbers, the length of a note in milliseconds and its pitch in
// hertz, with spaces or newlines between them and a zero pitch for a
// rest. The write does not come back until the tune is over, so its
// length is the length of the music:
//
//	write /dev/speaker '200 660 200 880 400 440'
//
// A note is a minute at most and a tune half a minute, so a line with
// a wrong number in it holds up the shell for a while and no longer.
// Anything that is not a number ends the tune where it stands.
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

// The number starting at s[i]: its value in v, one past its last byte
// in j. The answer is false when there is no number there, and then
// nothing has moved.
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
		// Eight digits is more than any note or pitch needs, so a
		// longer number keeps its first digits instead of running
		// over into the wrong note.
		if (acc < 10000000) {
			acc = (acc * 10) + ((s[n] - ('0': u8)): u64);
		};
	};
	*j = k;
	*v = acc;
	return true;
};

// What can come between the two halves of a pair.
fn spk_ws(c: u8) bool = {
	return c == (' ': u8) || c == ('\n': u8) || c == ('\t': u8)
		|| c == ('\r': u8);
};

// Byte-order helpers for the on-disk format. A superblock sector carries two
// copies of a small header (magic "BUNX3", root, next block, generation,
// checksum) and one write-ahead log of a directory entry change. A directory
// block is a count byte, up to eleven 42-byte entries, a generation and a
// checksum. The magic changed from BUNX2 because those disks have neither
// copies nor checksums and must not be mistaken for this format.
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
	b[base + 4] = '3': u8;
	wle(b, base + 8, DROOT);
	wle(b, base + 12, dnext);
	wle(b, base + 16, gen);
	wle(b, base + 20, dcrc(b[base..base + 20]));
};

fn sb_copy_gen(b: []u8, base: size, next: *u32) u32 = {
	if (b[base] != 'B' || b[base + 1] != 'U' || b[base + 2] != 'N'
			|| b[base + 3] != 'X' || b[base + 4] != '3') {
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
	for (let i = 0z; i < 42; i += 1) {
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
		dblock: u32, dlen: u32) void = {
	for (let i = 0z; i < 42; i += 1) {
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
};

fn entry_from_node(b: []u8, off: size, id: size) void = {
	const cn = &nodes[id];
	entry_put(b, off, if (cn.isdir) 2 else 1, cn.nam[..cn.nlen],
		cn.dblock, cn.dlen);
};

// Rolls back an entry whose directory block was not written with the logged
// generation, or acknowledges one that was. The log is then cleared in both
// superblock copies so the same write is never replayed twice.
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
	const applied = rle(b, DCRC) == dcrc(b[..DCRC]) && rle(b, DGEN) == gen;
	if (!applied) {
		const idx = rle(sblog, LOGIDX): size;
		if (idx >= DENTS) {
			return;
		};
		b[0] = (rle(sblog, LOGOLDC)): u8;
		const off = 1 + idx * 42;
		for (let i = 0z; i < 42; i += 1) {
			b[off + i] = sblog[LOGOLD + i];
		};
		wle(b, DGEN, gen + 1);
		wle(b, DCRC, dcrc(b[..DCRC]));
		if (!block::write(dsect(parent), b[..])) {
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

fn dir_build(id: size, b: []u8, gen: u32) bool = {
	const nd = &nodes[id];
	if (nd.nchild > DENTS) {
		return false;
	};
	for (let i = 0z; i < 512; i += 1) {
		b[i] = 0;
	};
	b[0] = nd.nchild: u8;
	for (let i = 0z; i < nd.nchild; i += 1) {
		entry_from_node(b[..], 1 + i * 42, nd.children[i]);
	};
	wle(b, DGEN, gen);
	wle(b, DCRC, dcrc(b[..DCRC]));
	return true;
};

fn dsave_dir_gen(id: size, gen: u32) bool = {
	let b: [512]u8 = [0...];
	if (!dir_build(id, b[..], gen)) {
		return false;
	};
	if (!block::write(dsect(nodes[id].dblock), b[..])) {
		return false;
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
	// Reserve the whole file first. Growing a buffer a sector at a time loses
	// what was copied so far: wreserve carries nd.wlen bytes over, and that
	// count is only known once every sector has been read.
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
	if (dseenn >= DSEEN || nnodes >= MAXNODE - 8) {
		return;
	};
	for (let i = 0z; i < dseenn; i += 1) {
		if (dseen[i] == blk) {
			console::print("fs: directory loop at block ");
			console::printnum(blk: u64);
			console::println("");
			return;
		};
	};
	dseen[dseenn] = blk;
	dseenn += 1;
	let b: [512]u8 = [0...];
	if (!block::read(dsect(blk), b[..])) {
		return;
	};
	const cnt = b[0]: size;
	if (cnt > DENTS || rle(b, DCRC) != dcrc(b[..DCRC])) {
		console::print("fs: bad directory block ");
		console::printnum(blk: u64);
		console::println("");
		return;
	};
	nodes[id].dgen = rle(b, DGEN);
	for (let i = 0z; i < cnt; i += 1) {
		const off = 1 + i * 42;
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
		if (isdir) {
			link(id, child);
			dload_dir(child, nodes[child].dblock);
		} else {
			nodes[child].writable = true;
			dpull(child);
			link(id, child);
		};
	};
};

fn dstore(id: size) bool = {
	const nd = &nodes[id];
	const parent = dfind_parent(id);
	if (parent == NOCHILD) {
		return false;
	};
	const idx = dfind_index(parent, id);
	if (idx == NOCHILD || idx >= DENTS) {
		return false;
	};
	let oldent: [42]u8 = [0...];
	entry_from_node(oldent[..], 0, id);
	let newent: [42]u8 = [0...];
	// A zero length is a real write: it truncates the file. Every nonempty
	// write takes a fresh run. Reusing the old blocks would leave the old
	// directory entry describing half-written data if the machine stopped in
	// the middle; old runs are left for fsck to reclaim.
	const need = ((nd.wlen + 511) / 512): u32;
	let first = 0u32;
	if (need == 0) {
		nd.dblock = 0;
	};
	if (need > 0) {
		first = dnext;
		dnext += need;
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
	link(root, mntroot);
	// The record at the front of the disk says where the filesystem is.
	// Without one the filesystem goes after the kernel, where installing
	// Bunix will not write over it.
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
	link(root, dev);
	link(root, proc);

	const hello = mknode("hello", false);
	let hellos: str = "hello from the Bunix File Protocol\n";
	nodes[hello].content = *(&hellos: *[]u8);
	link(root, hello);

	// /tmp belongs to every namespace, shared or private: a ported program
	// expects somewhere writable to exist without creating it first.
	link(root, mknode("tmp", true));

	// /apps/<name> is the shape every installed program gets: a folder with
	// its own image and data, rather than loose files in the root. The shell
	// finds images by their last path element, so doom, /bin/doom and
	// /apps/doom/doom all name the same program. Adding another application
	// uses this same pattern; nothing here is specific to one game.
	const apps = mknode("apps", true);
	link(root, apps);
	const doomdir = mknode("doom", true);
	link(apps, doomdir);
	const wad = mknode("doom1.wad", false);
	nodes[wad].content = user::wad();
	link(doomdir, wad);
	const doomimg = mknode("doom", false);
	nodes[doomimg].content = [];
	for (let i = 0z; i < len(user::programs); i += 1) {
		if (user::programs[i].nam == "doom") {
			nodes[doomimg].fsize = user::programs[i].bytes: u64;
		};
	};
	link(doomdir, doomimg);

	// /usr/include holds the compiler's own headers, and /usr/src the examples
	// it is expected to be able to compile. Both are tables built at compile
	// time by tools/embed.py.
	const usr = mknode("usr", true);
	link(root, usr);
	usrroot = usr;
	const inc = mknode("include", true);
	link(usr, inc);
	for (let i = 0z; i < len(user::headers); i += 1) {
		link_into(inc, *(&user::headers[i].nam: *[]u8), user::headers[i].bytes);
	};

	// Create /usr/lib and populate with CRT startup files
	const lib = mknode("lib", true);
	link(usr, lib);
	for (let i = 0z; i < len(user::crts); i += 1) {
		const id = mknode(*(&user::crts[i].nam: *str), false);
		nodes[id].content = user::crts[i].bytes;
		link(lib, id);
	};
	for (let i = 0z; i < len(user::libcs); i += 1) {
		const id = mknode(*(&user::libcs[i].nam: *str), false);
		nodes[id].content = user::libcs[i].bytes;
		link(lib, id);
	};

	const share = mknode("src", true);
	link(usr, share);
	for (let i = 0z; i < len(user::srcs); i += 1) {
		const c = mknode(*(&user::srcs[i].nam: *str), false);
		nodes[c].content = user::srcs[i].bytes;
		link(share, c);
	};
	// The compiler, its runtime and the small C programs are built from these
	// sources. They are in the kernel like the headers are, so a disk boot can
	// inspect and rebuild the tools it is using without a host tree.
	for (let i = 0z; i < len(user::csrcs); i += 1) {
		link_into(share, *(&user::csrcs[i].nam: *[]u8), user::csrcs[i].bytes);
	};

	// /dock is where services wait to be found. A program posts a name here
	// and another weaves it into its own namespace; the kernel only holds the
	// alias, not a copy of the service's files.
	const dock = mknode("dock", true);
	link(root, dock);
	dockroot = dock;

	const bin = mknode("bin", true);
	link(root, bin);
	binroot = bin;
	// One /bin entry per program image, taken from the same table the loader
	// reads, so the names here can never drift from what the shell can run.
	for (let i = 0z; i < len(user::programs); i += 1) {
		const nm = *(&user::programs[i].nam: *str);
		const id = mknode(nm, false);
		nodes[id].content = [];
		nodes[id].fsize = user::programs[i].bytes: u64;
		link(bin, id);
	};

	link(dev, mknode("null", false));

	const cons = mknode("cons", false);
	nodes[cons].wdev = &console::write;
	link(dev, cons);

	const note = mknode("note", false);
	nodes[note].writable = true;
	link(dev, note);

	const disk = mknode("disk", false);
	nodes[disk].gdsk = &disk_gen;
	nodes[disk].wdsk = &disk_wdev;
	link(dev, disk);

	const kernel = mknode("kernel", false);
	nodes[kernel].gdsk = &kernel_gen;
	link(dev, kernel);

	const bootsec = mknode("bootsec", false);
	nodes[bootsec].gdsk = &bootsec_gen;
	link(dev, bootsec);

	const stage2 = mknode("stage2", false);
	nodes[stage2].gdsk = &stage2_gen;
	link(dev, stage2);

	// The screen as a file: pixels packed 32-bit, tightly, width by height.
	// Writing it draws; reading it takes back what is on the screen. A
	// program with a drawing window of its own is answered out of that
	// window instead, as fb_write and fb_read above decide.
	const fbdev = mknode("fb", false);
	nodes[fbdev].gdsk = &fb_read;
	nodes[fbdev].wdsk = &fb_write;
	link(dev, fbdev);

	const fbshow = mknode("fbpresent", false);
	nodes[fbshow].wdsk = &fb_present_write;
	link(dev, fbshow);

	// The keyboard as a file: key edges, make and break, for a program that
	// holds several keys at once.
	const kbd = mknode("kbd", false);
	nodes[kbd].gdsk = &kbd_read;
	link(dev, kbd);

	// The pointer as a file: movement and buttons as 64-bit words, for the
	// program whose window the pointer is on.
	const mousefile = mknode("mouse", false);
	nodes[mousefile].gdsk = &mouse_read;
	link(dev, mousefile);

	// A drawing window as a file: read it for the size of the picture to
	// draw, write the program's name to ask for a window of one's own, and
	// write at offset 1 to fill the screen with it or put it back.
	const winfile = mknode("win", false);
	nodes[winfile].gdsk = &win_read;
	nodes[winfile].wdsk = &win_write;
	link(dev, winfile);

	// A compositor is a program now. These are the generic channels it uses
	// to hear tagged console output, take frames from drawing programs,
	// answer surface requests, and name the session that owns the keyboard.
	// The kernel knows none of the desktop's policy.
	const sessionout = mknode("sessionout", false);
	nodes[sessionout].gdsk = &session::out_read;
	link(dev, sessionout);

	const gfxframe = mknode("gfxframe", false);
	nodes[gfxframe].gdsk = &gfx::frame_read;
	link(dev, gfxframe);

	const gfxreq = mknode("gfxreq", false);
	nodes[gfxreq].gdsk = &gfx::req_read;
	link(dev, gfxreq);

	const gfxreply = mknode("gfxreply", false);
	nodes[gfxreply].wdsk = &gfx::reply_write;
	link(dev, gfxreply);

	const flip = mknode("flip", false);
	nodes[flip].gdsk = &gfx::flip_read;
	nodes[flip].wdsk = &gfx::flip_write;
	link(dev, flip);

	const sessionfocus = mknode("sessionfocus", false);
	nodes[sessionfocus].wdsk = &session_focus_write;
	link(dev, sessionfocus);

	const fbconsole = mknode("fbconsole", false);
	nodes[fbconsole].wdsk = &fb_console_write;
	link(dev, fbconsole);

	const sessionspawn = mknode("sessionspawn", false);
	nodes[sessionspawn].wdsk = &session_spawn_write;
	link(dev, sessionspawn);

	const weave = mknode("weave", false);
	nodes[weave].wdsk = &weave_write;
	link(dev, weave);

	const dockctl = mknode("dockctl", false);
	nodes[dockctl].wdsk = &dock_write;
	link(dev, dockctl);

	const gfxdims = mknode("gfxdims", false);
	nodes[gfxdims].wdsk = &gfx_dims_write;
	link(dev, gfxdims);

	const sessionfresh = mknode("sessionfresh", false);
	nodes[sessionfresh].wdsk = &session_fresh_write;
	link(dev, sessionfresh);

	const sessionexit = mknode("sessionexit", false);
	nodes[sessionexit].gdsk = &session::exit_read;
	link(dev, sessionexit);

	const sessionbind = mknode("sessionbind", false);
	nodes[sessionbind].wdsk = &session::bind;
	link(dev, sessionbind);

	// The speaker as a file: a write is a tune and does not come back
	// until the tune is over. It is the device a program makes music
	// with by writing numbers to it, the way it writes bytes to any
	// other file.
	const spk = mknode("speaker", false);
	nodes[spk].wdsk = &speaker_write;
	link(dev, spk);

	// The sound card as a file: a write is PCM in the format /dev/audioctl
	// says, and it plays. This is the file every program uses, so a game
	// needs no code of its own for the card and the machine needs no
	// second sound API.
	const audio = mknode("audio", false);
	nodes[audio].wdsk = &sound::audio_write;
	link(dev, audio);

	// The format of that PCM, as "rate channels bits", and "stop" to end
	// what is playing. Reading it says what the card is set to.
	const actl = mknode("audioctl", false);
	nodes[actl].gdsk = &sound::audioctl_read;
	nodes[actl].wdsk = &sound::audioctl_write;
	link(dev, actl);

	const version = mknode("version", false);
	nodes[version].gen = &gen_version;
	link(proc, version);

	const uptime = mknode("uptime", false);
	nodes[uptime].gen = &gen_uptime;
	link(proc, uptime);

	// The clock as a file, and the screen's size: what a program that draws
	// rather than types needs to pace itself and lay a frame out.
	const millisfile = mknode("millis", false);
	nodes[millisfile].gen = &gen_millis;
	link(proc, millisfile);

	const fbgeom = mknode("fb", false);
	nodes[fbgeom].gen = &gen_fbgeom;
	link(proc, fbgeom);

	const memfile = mknode("mem", false);
	nodes[memfile].gen = &gen_mem;
	link(proc, memfile);

	const threads = mknode("threads", false);
	nodes[threads].gen = &gen_threads;
	link(proc, threads);

	const self = mknode("self", false);
	nodes[self].gen = &gen_self;
	link(proc, self);

	const sessions = mknode("sessions", false);
	nodes[sessions].gen = &gen_sessions;
	link(proc, sessions);

	const files = mknode("files", false);
	nodes[files].gen = &gen_files;
	link(proc, files);

	const diskstat = mknode("disk", false);
	nodes[diskstat].gen = &gen_disk;
	link(proc, diskstat);

	const audiostat = mknode("audio", false);
	nodes[audiostat].gen = &sound::audio_status;
	link(proc, audiostat);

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

// A fresh namespace keeps the shared /dev and /proc as binds and adds its own
// writable /tmp; everything else the process makes stays private to it.
fn ns_root_make() size = {
	const r = mknode("/", true);
	link(r, devroot);
	link(r, procroot);
	link(r, usrroot);
	link(r, binroot);
	link(r, dockroot);
	link(r, mknode("tmp", true));
	return r;
};

export fn ns_install(id: size, fresh: bool) void = {
	if (id >= MAXNS) {
		return;
	};
	const base = if (fresh) ns_root_make() else root;
	// A process that shares the tree starts where the one that started it
	// is, so a program a shell runs sees the same directory the shell is
	// in. A process with a tree of its own starts at the top of it, since
	// the place the parent is in is not in that tree.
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

// Frees the private nodes of a dead process; the shared binds stay put. A bind
// is a whole tree the namespace does not own, so freeing one would take the
// files away from every other namespace too: /usr and /bin went missing from
// the shell once the first `user` program had exited, because its /usr and
// /bin were freed along with its own /tmp.
fn bound(id: size) bool = {
	return id == devroot || id == procroot || id == usrroot
		|| id == binroot || id == dockroot || nodes[id].alias != 0;
};

export fn ns_reap(id: size) void = {
	// A program that leaves takes its sound and its posted names with it,
	// and gives back every tree it borrowed into its namespace.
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
			// A posted service keeps its own name but walking through it
			// carries on in the tree the publisher posted.
			return if (nodes[c].alias != 0) nodes[c].alias else c;
		};
	};
	return NOCHILD;
};

fn unlink(id: size) void = {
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

// A path is at most this long. The tree is shallow and the names are short,
// so anything longer is a mistake rather than a path.
def PATHMAX: size = 512;
// The deepest a path can be before the segments have to be given up on.
def MAXSEG: size = 32;

let pathbuf: [PATHMAX]u8 = [0...];
let joinbuf: [PATHMAX]u8 = [0...];
let normbuf: [PATHMAX]u8 = [0...];

// The absolute path of a node, found by walking up the tree. The parent of a
// node is found by scanning, which is slow, but a path is asked for rarely:
// only when a program asks where it is.
fn path_of(id: size) str = {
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

// Folds "." and ".." out of an absolute path.
fn normalize(src: []u8) str = {
	normbuf[0] = ('/': u8);
	let n = 1z;
	// Where each segment of the path starts, so ".." can take the last one
	// off again.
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

// Turns a path as it was written into an absolute one. A relative path is
// taken from the directory the process is in, so a program can walk about
// without being told where it was started.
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

// A path resolves straight to a node id. The old route sent a string of wire
// messages (proto, attach, one walk per component) and ended at a 2 KiB
// message buffer, which capped every read at that size and was the single
// biggest cost in the compiler's file handling. Nothing here needs the wire:
// the "server" is this same file.
fn lookup(path: []u8) size = {
	const p = resolve(path);
	return lookup_abs(*(&p: *[]u8));
};

// The same, for a path that is already absolute. Keeping the two apart
// matters: resolve() writes into a buffer the path may be pointing at, so a
// caller that has already resolved a path must not have it resolved again.
fn lookup_abs(path: []u8) size = {
	let id = cur().root;
	let start = 0z;
	for (let i = 0z; i <= len(path); i += 1) {
		if (i == len(path) || path[i] == ('/': u8)) {
			if (i > start) {
				id = find(id, path[start..i]);
				if (id == NOCHILD) {
					return NOCHILD;
				};
			};
			start = i + 1;
		};
	};
	return id;
};

// Moves the process into a directory. The path is taken as it is written, so
// a relative one is from where the process already is.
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

// Where the process is, as an absolute path.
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

// Hand a node's bytes to dest, filling at most len(dest) of it. A regular
// file yields its contents; a directory yields its name listing.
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

// Reads a file from an offset, which is what a file too big to be held in
// memory needs.
export fn read_at(path: str, off: u64, dest: []u8) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return 0;
	};
	const nd = &nodes[id];
	match (nd.gdsk) {
	case let g: *fn(buf: []u8, off: u64, n: size) size =>
		return g(dest, off, len(dest));
	case null => void;
	};
	// A file held whole: its bytes are in memory already, so the part from
	// the offset on is copied straight out, however big the file is - a
	// game's data file is megabytes, and staging it through the scratch
	// buffer would serve it four kilobytes at a time and no further.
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
	// A writable file is held whole in its node buffer, so an offset read can
	// copy straight out of it. Staging it through filebuf would cap every read
	// at BUFSZ, which stops a program from copying an executable it just built.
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
	// Everything else is read whole and served from the offset on.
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
};

// Size and type without moving any bytes. The old route to a stat was to read
// the whole file and count, which made every stat(2) cost as much as a read.
export fn stat(path: str, out: *filestat) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return false;
	};
	const nd = &nodes[id];
	out.isdir = nd.isdir;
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
		// A plain "write this file" makes the file when it is not there yet.
		// Without this the first write of a new file simply vanished.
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
	// What was just written is the whole file; a longer previous version must
	// not leave a tail behind.
	nd.wlen = len(data);
	if (nd.disk) {
		_ = dstore(id);
	};
	return len(data);
};

// Writes to a file at an offset, which is what putting a file onto a disk
// needs: the kernel is bigger than any one buffer.
export fn write_at(path: str, data: []u8, off: u64) size = {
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
	// A file that is held whole: the part from the offset on is put in,
	// and the rest is left as it was.
	if (!nd.writable) {
		return 0;
	};
	// The whole file is already in its node buffer, including one loaded
	// from disk. An offset past the end is an error, not an underflow that
	// would turn the remaining length into a huge copy.
	const whole = nd.wlen;
	if (off > (whole: u64)) {
		return 0;
	};
	let n = len(data);
	const room = (whole: u64) - off;
	if ((n: u64) > room) {
		n = room: size;
	};
	const end = off + (n: u64);
	if (n == 0) {
		return 0;
	};
	if (!wreserve(nd, end: size)) {
		return 0;
	};
	for (let i = 0z; i < n; i += 1) {
		*((nd.wbuf + (off + (i: u64)): uintptr): *u8) = data[i];
	};
	if (end > (nd.wlen: u64)) {
		nd.wlen = end: size;
	};
	if (nd.disk) {
		_ = dstore(id);
	};
	return n;
};

// Writes to a file at an offset, making the file longer when the writing
// goes past its end. This is what sending the output of a program to a file
// needs: the pieces arrive one at a time, each one after the last.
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
	};
	if (nd.disk) {
		_ = dstore(id);
	};
	return len(data);
};

// Adds to the end of a file, making it when it is not there yet.
export fn append_file(path: str, data: []u8) size = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD) {
		return write_file(path, data);
	};
	return append_at(path, data, (nodes[id].wlen: u64));
};

export fn create(path: str, isdir: bool) bool = {
	// The path is made absolute first, so a name with no slash in it lands
	// in the directory the process is in rather than nowhere at all.
	const p = resolve(*(&path: *[]u8));
	const pb = *(&p: *[]u8);
	// A path that ends in a slash names a directory. The slash is taken
	// off before the name is cut out, so /tmp/foo/ names foo.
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
	// Nothing after the last slash names nothing at all: the root itself,
	// or a name like "." once it is resolved. A program may well ask to
	// make a directory that is really the root - an application asking to
	// make its configuration directory as "." - and the answer is no.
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
	if (nodes[pid].disk && nodes[pid].nchild >= DENTS) {
		return false;
	};
	if (find(pid, base) != NOCHILD) {
		return false;
	};
	const child = mknode(*(&base: *str), isdir);
	nodes[child].writable = !isdir;
	link(pid, child);
	if (nodes[pid].disk) {
		nodes[child].disk = true;
		if (isdir) {
			nodes[child].dblock = dalloc();
			_ = dsave_dir(child);
		};
		// The parent gains one entry at the end. Logging the empty old
		// entry makes an interruption recoverable either way.
		let oldent: [42]u8 = [0...];
		let newent: [42]u8 = [0...];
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

export fn remove(path: str) bool = {
	const id = lookup(*(&path: *[]u8));
	if (id == NOCHILD || id == cur().root) {
		return false;
	};
	// The directory a process is in cannot go: the process would be left
	// pointing at a node that is no longer there.
	if (id == cur().cwd) {
		return false;
	};
	if (nodes[id].isdir && nodes[id].nchild > 0) {
		return false;
	};
	const parent = dfind_parent(id);
	const wasdisk = nodes[id].disk;
	let oldent: [42]u8 = [0...];
	let idx = NOCHILD;
	let oldcnt = 0z;
	if (wasdisk && parent != NOCHILD) {
		idx = dfind_index(parent, id);
		oldcnt = nodes[parent].nchild;
		if (idx != NOCHILD) {
			entry_from_node(oldent[..], 0, id);
		};
	};
	unlink(id);
	free_node(id);
	if (wasdisk && parent != NOCHILD && idx != NOCHILD) {
		let newent: [42]u8 = [0...];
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
