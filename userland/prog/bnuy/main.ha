use http;
use lib;
use registry;
use rt;
use tls;


def SOURCE: str = "https://raw.githubusercontent.com/odxnoj-sh/bunix-pkgs/main/";
def ETC: str = "/mnt/etc";
def CONF: str = "/mnt/etc/bnuy";
def REPO: str = "/mnt/etc/bnuy/repo";
def INDEX: str = "/mnt/etc/bnuy/index";
def ARCH: str = "x86_64";
def MAXINDEX: size = 65536;
def MAXTEXT: size = 4096;
def BASE: u64 = 0x400000;
def TOP: u64 = 0x2400000;

let conn: http::conn = http::conn { sock = -1, ... };
let block: [16384]u8 = [0...];
let source: [http::MAXURL]u8 = [0...];
let nsource: size = 0;
let index: []u8 = [];
let newtext: [MAXTEXT]u8 = [0...];
let oldtext: [MAXTEXT]u8 = [0...];
let names: [MAXTEXT]u8 = [0...];

fn say(parts: str...) void = {
	for (let i = 0z; i < len(parts); i += 1) {
		rt::print(parts[i]);
	};
	rt::println("");
};

fn fail(parts: str...) bool = {
	rt::print("bnuy: ");
	say(parts...);
	return false;
};

fn cat(buf: []u8, parts: str...) str = {
	let n = 0z;
	for (let i = 0z; i < len(parts); i += 1) {
		const b = *(&parts[i]: *[]u8);
		if (len(b) > len(buf) - n) {
			fail("a name is too long");
			rt::exit_with(1);
		};
		buf[n..n + len(b)] = b[..];
		n += len(b);
	};
	return text_of(buf[..n]);
};

fn path_of(buf: []u8, name: []u8, file: str) str =
	cat(buf, registry::ROOT, "/", text_of(name), "/", file);

fn load_source() void = {
	nsource = rt::readfile(REPO, source[..]);
	for (nsource > 0 && source[nsource - 1] <= ' ') {
		nsource -= 1;
	};
	if (nsource == 0) {
		nsource = len(*(&cat(source[..], SOURCE): *[]u8));
	};
};

fn open(path: str...) bool = {
	let buf: [http::MAXURL]u8 = [0...];
	let n = nsource;
	buf[..n] = source[..n];
	const rest = cat(buf[n..], path...);
	n += len(*(&rest: *[]u8));
	const url = buf[..n];
	if (!lib::has_prefix(url, *(&"https://": *[]u8))) {
		return fail("the repository address must start with https://");
	};
	if (!http::open(&conn, url)) {
		return fail("cannot fetch ", text_of(url), ": ", conn.error);
	};
	if (conn.status == 404) {
		http::close(&conn);
		return fail("the repository does not have ", rest);
	};
	if (conn.status != 200) {
		http::close(&conn);
		return fail("the repository refused ", rest);
	};
	return true;
};

fn read_all(dest: []u8) (size | void) = {
	const n = http::fill(&conn, dest);
	if (n < 0) {
		fail("the download stopped: ", conn.error);
		return;
	};
	return n: size;
};

fn download(dir: str, f: *file, dest: str) bool = {
	if (!open(dir, text_of(f.name))) {
		return false;
	};
	defer http::close(&conn);
	if (rt::exists(dest) && !rt::remove(dest) || !rt::create(dest)) {
		return fail("cannot write ", dest);
	};
	let h = tls::hash_new();
	let total = 0u64;
	for (true) {
		const n = match (read_all(block[..])) {
		case let n: size =>
			yield n;
		case void =>
			return false;
		};
		if (n == 0) {
			break;
		};
		total += n: u64;
		if (total > f.bytes) {
			break;
		};
		tls::hash_add(&h, block[..n]);
		if (rt::appendto(dest, block[..n]) != n) {
			return fail("cannot write ", dest, ": the disk is full");
		};
	};
	const sum = tls::hash_sum(&h);
	if (total != f.bytes || !lib::str_eq(sum[..], f.sum[..])) {
		return fail(text_of(f.name), " does not match its checksum");
	};
	return true;
};

fn get16(b: []u8, at: size) u64 = b[at]: u64 | b[at + 1]: u64 << 8;

fn get64(b: []u8, at: size) u64 = {
	let v = 0u64;
	for (let i = 8z; i > 0; i -= 1) {
		v = v << 8 | b[at + i - 1];
	};
	return v;
};

fn is_program(path: str, bytes: u64) bool = {
	let h: [64]u8 = [0...];
	if (rt::readat(path, 0, h[..]) != 64) {
		return false;
	};
	const magic: [7]u8 = [0x7F, 'E', 'L', 'F', 2, 1, 1];
	if (!lib::str_eq(h[..7], magic[..]) || get16(h, 16) != 2
			|| get16(h, 18) != 62 || get16(h, 54) != 56) {
		return false;
	};
	const entry = get64(h, 24);
	const off = get64(h, 32);
	const count = get16(h, 56);
	if (count == 0 || count > 64 || off > bytes
			|| count * 56 > bytes - off) {
		return false;
	};
	let runs = false;
	for (let i = 0u64; i < count; i += 1) {
		let p: [56]u8 = [0...];
		if (rt::readat(path, off + i * 56, p[..]) != 56) {
			return false;
		};
		if (get16(p, 0) != 1 || get16(p, 2) != 0) {
			continue;
		};
		const from = get64(p, 8);
		const addr = get64(p, 16);
		const held = get64(p, 32);
		const need = get64(p, 40);
		if (held > need || from > bytes || held > bytes - from
				|| addr < BASE || addr > TOP || need > TOP - addr) {
			return false;
		};
		if (entry >= addr && entry < addr + need) {
			runs = true;
		};
	};
	return runs;
};

fn installed(name: []u8, text: []u8, m: *manifest) bool = {
	let buf: [128]u8 = [0...];
	const n = rt::readfile(path_of(buf[..], name, "manifest"), text);
	return n > 0 && parse(text[..n], m);
};

fn final_name(m: *manifest, f: *file) str =
	text_of(if (lib::str_eq(f.name, m.exec)) m.name else f.name);

fn drop_new(m: *manifest) void = {
	let buf: [128]u8 = [0...];
	for (let i = 0z; i < m.nfiles; i += 1) {
		const name = final_name(m, &m.files[i]);
		const path = cat(buf[..], registry::ROOT, "/", text_of(m.name),
			"/", name, ".new");
		if (rt::exists(path)) {
			_ = rt::remove(path);
		};
	};
	if (!rt::exists(path_of(buf[..], m.name, "manifest"))) {
		_ = rt::remove(cat(buf[..], registry::ROOT, "/",
			text_of(m.name)));
	};
};

fn fetch_files(m: *manifest) bool = {
	let dir: [128]u8 = [0...];
	const from = cat(dir[..], "packages/", text_of(m.name), "/",
		text_of(m.version), "/");
	for (let i = 0z; i < m.nfiles; i += 1) {
		const f = &m.files[i];
		let buf: [128]u8 = [0...];
		const dest = cat(buf[..], registry::ROOT, "/", text_of(m.name),
			"/", final_name(m, f), ".new");
		if (!download(from, f, dest)) {
			return false;
		};
		if (lib::str_eq(f.name, m.exec) && !is_program(dest, f.bytes)) {
			return fail(text_of(f.name),
				" is not a program for this machine");
		};
	};
	return true;
};

fn keeps(m: *manifest, name: str) bool = {
	for (let i = 0z; i < m.nfiles; i += 1) {
		if (final_name(m, &m.files[i]) == name) {
			return true;
		};
	};
	return false;
};

fn put_in_place(m: *manifest, text: []u8) bool = {
	let old = manifest { ... };
	const had = installed(m.name, oldtext[..], &old);
	for (let i = 0z; i < m.nfiles; i += 1) {
		let from: [128]u8 = [0...];
		let to: [128]u8 = [0...];
		const name = final_name(m, &m.files[i]);
		const dest = path_of(to[..], m.name, name);
		if (!rt::rename(cat(from[..], dest, ".new"), dest)) {
			return fail("cannot replace ", dest,
				"; run the install again");
		};
	};
	let buf: [128]u8 = [0...];
	const record = path_of(buf[..], m.name, "manifest");
	if (rt::writefile(record, text) != len(text)) {
		return fail("cannot write ", record, "; run the install again");
	};
	for (let i = 0z; had && i < old.nfiles; i += 1) {
		const name = final_name(&old, &old.files[i]);
		let path: [128]u8 = [0...];
		if (!keeps(m, name)) {
			_ = rt::remove(path_of(path[..], m.name, name));
		};
	};
	let image: [128]u8 = [0...];
	const path = path_of(image[..], m.name, text_of(m.name));
	if (!registry::set(m.name, *(&path: *[]u8), *(&"bnuy": *[]u8))) {
		return fail("cannot write the registry; run the install again");
	};
	return true;
};

fn fetch_manifest(name: []u8, version: []u8, m: *manifest) ([]u8 | void) = {
	let what = text_of(name);
	if (!open("packages/", what, "/", text_of(version), "/manifest")) {
		return;
	};
	defer http::close(&conn);
	const n = match (read_all(newtext[..])) {
	case let n: size =>
		yield n;
	case void =>
		return;
	};
	if (n == len(newtext) || !parse(newtext[..n], m)
			|| !lib::str_eq(m.name, name)
			|| !lib::str_eq(m.version, version)) {
		fail("the manifest of ", what, " is not valid");
		return;
	};
	if (!eq(m.arch, ARCH)) {
		fail(what, " is for ", text_of(m.arch), ", not ", ARCH);
		return;
	};
	if (m.abi != rt::ABI) {
		fail(what, " was built for another version of Bunix");
		return;
	};
	return newtext[..n];
};

fn note_needs(m: *manifest) void = {
	let rest = m.needs;
	for (len(rest) > 0) {
		const name = pop_word(&rest);
		let buf: [128]u8 = [0...];
		if (good_name(name)
				&& !rt::exists(path_of(buf[..], name, "manifest"))) {
			say(text_of(m.name), " needs ", text_of(name),
				", which is not installed");
		};
	};
};

fn install(name: []u8, version: []u8) bool = {
	let buf: [128]u8 = [0...];
	if (rt::exists(cat(buf[..], "/bin/", text_of(name)))) {
		return fail(text_of(name), " is a command of the system");
	};
	let m = manifest { ... };
	const old = installed(name, oldtext[..], &m);
	if (old && lib::str_eq(m.version, version)) {
		say(text_of(name), " ", text_of(version),
			" is already installed");
		return true;
	};
	if (!old && len(registry::find(name)) > 0) {
		return fail(text_of(name), " was added with reg, remove it there first");
	};
	const text = match (fetch_manifest(name, version, &m)) {
	case let t: []u8 =>
		yield t;
	case void =>
		return false;
	};
	const dir = cat(buf[..], registry::ROOT, "/", text_of(name));
	if (!rt::isdir(dir) && !rt::mkdir(dir)) {
		return fail("cannot make ", dir);
	};
	say("fetching ", text_of(name), " ", text_of(version));
	if (!fetch_files(&m)) {
		drop_new(&m);
		return false;
	};
	if (!put_in_place(&m, text)) {
		return false;
	};
	say("installed ", text_of(name), " ", text_of(version));
	note_needs(&m);
	return true;
};

fn load_index() bool = {
	const p = rt::page_alloc((MAXINDEX / 4096): u64);
	if (p == 0) {
		return fail("out of memory");
	};
	const buf = (p: *[MAXINDEX]u8)[..];
	index = buf[..rt::readfile(INDEX, buf)];
	return len(index) > 0 || fail("no package list, run bnuy update");
};

fn index_entry(rest: *[]u8, name: *[]u8, version: *[]u8, about: *[]u8) bool = {
	for (len(rest) > 0) {
		let line = pop_line(rest);
		*name = pop_word(&line);
		*version = pop_word(&line);
		*about = line;
		if (len(*name) > 0) {
			return true;
		};
	};
	return false;
};

fn newest(name: []u8, version: *[]u8, about: *[]u8) bool = {
	let rest = index;
	let n: []u8 = [];
	let v: []u8 = [];
	let a: []u8 = [];
	*version = [];
	for (index_entry(&rest, &n, &v, &a)) {
		if (lib::str_eq(n, name)
				&& (len(*version) == 0 || newer(v, *version))) {
			*version = v;
			*about = a;
		};
	};
	return len(*version) > 0;
};

fn good_index(text: []u8) (size | void) = {
	let rest = text;
	let count = 0z;
	let n: []u8 = [];
	let v: []u8 = [];
	let a: []u8 = [];
	for (index_entry(&rest, &n, &v, &a)) {
		if (!good_name(n) || !good_name(v) || !plain(a)) {
			return;
		};
		count += 1;
	};
	return count;
};

fn conf_dir() bool =
	(rt::isdir(ETC) || rt::mkdir(ETC)) && (rt::isdir(CONF) || rt::mkdir(CONF))
		|| fail("cannot make ", CONF);

fn update() bool = {
	const p = rt::page_alloc((MAXINDEX / 4096): u64);
	if (p == 0) {
		return fail("out of memory");
	};
	const buf = (p: *[MAXINDEX]u8)[..];
	if (!open("index")) {
		return false;
	};
	defer http::close(&conn);
	const n = match (read_all(buf)) {
	case let n: size =>
		yield n;
	case void =>
		return false;
	};
	const count = match (good_index(buf[..n])) {
	case let k: size =>
		yield k;
	case void =>
		return fail("the package list is not valid");
	};
	if (count == 0 || n == len(buf)) {
		return fail("the package list is not valid");
	};
	if (!conf_dir() || rt::writefile(INDEX, buf[..n]) != n) {
		return fail("cannot write ", INDEX);
	};
	rt::printnum(count: u64);
	rt::println(" packages listed");
	return true;
};

fn lower(c: u8) u8 = if (c >= 'A' && c <= 'Z') c + 32 else c;

fn holds(b: []u8, q: []u8) bool = {
	for (let i = 0z; i + len(q) <= len(b); i += 1) {
		let k = 0z;
		for (k < len(q) && lower(b[i + k]) == lower(q[k])) {
			k += 1;
		};
		if (k == len(q)) {
			return true;
		};
	};
	return false;
};

fn search(q: []u8) bool = {
	if (!load_index()) {
		return false;
	};
	let rest = index;
	let n: []u8 = [];
	let v: []u8 = [];
	let a: []u8 = [];
	let found = false;
	for (index_entry(&rest, &n, &v, &a)) {
		let best: []u8 = [];
		let about: []u8 = [];
		if (!newest(n, &best, &about) || !lib::str_eq(best, v)) {
			continue;
		};
		if (holds(n, q) || holds(a, q)) {
			say(text_of(n), " ", text_of(v), "  ", text_of(a));
			found = true;
		};
	};
	return found || fail("nothing matches ", text_of(q));
};

fn each_installed(act: *fn(name: []u8, version: []u8) bool) bool = {
	let rest = names[..rt::readdir(registry::ROOT, names[..])];
	let ok = true;
	for (len(rest) > 0) {
		const name = pop_line(&rest);
		let m = manifest { ... };
		let text: [MAXTEXT]u8 = [0...];
		if (good_name(name) && installed(name, text[..], &m)) {
			ok = act(name, m.version) && ok;
		};
	};
	return ok;
};

fn show(name: []u8, version: []u8) bool = {
	say(text_of(name), " ", text_of(version));
	return true;
};

fn renew(name: []u8, version: []u8) bool = {
	let v: []u8 = [];
	let about: []u8 = [];
	if (!newest(name, &v, &about) || !newer(v, version)) {
		return true;
	};
	return install(name, v);
};

fn info(name: []u8) bool = {
	let m = manifest { ... };
	const have = installed(name, oldtext[..], &m);
	let v: []u8 = [];
	let about: []u8 = [];
	const listed = load_index() && newest(name, &v, &about);
	if (!have && !listed) {
		return fail("no package called ", text_of(name));
	};
	say("name       ", text_of(name));
	say("about      ", text_of(if (listed) about else m.about));
	say("available  ", if (listed) text_of(v) else "no");
	say("installed  ", if (have) text_of(m.version) else "no");
	if (have) {
		let bytes = 0u64;
		for (let i = 0z; i < m.nfiles; i += 1) {
			bytes += m.files[i].bytes;
		};
		rt::print("size       ");
		rt::printnum(bytes);
		rt::println(" bytes");
	};
	if (len(m.needs) > 0) {
		say("needs      ", text_of(m.needs));
	};
	return true;
};

fn add(name: []u8, version: []u8) bool = {
	if (!good_name(name) || (len(version) > 0 && !good_name(version))) {
		return fail("not a package name");
	};
	if (len(version) > 0) {
		return install(name, version);
	};
	let v: []u8 = [];
	let about: []u8 = [];
	if (!load_index()) {
		return false;
	};
	if (!newest(name, &v, &about)) {
		return fail("no package called ", text_of(name));
	};
	return install(name, v);
};

fn remove(name: []u8) bool = {
	let m = manifest { ... };
	if (!good_name(name) || !installed(name, oldtext[..], &m)) {
		return fail(text_of(name), " is not installed");
	};
	if (!registry::drop(name)) {
		return fail("cannot write the registry");
	};
	let buf: [128]u8 = [0...];
	for (let i = 0z; i < m.nfiles; i += 1) {
		const path = path_of(buf[..], name, final_name(&m, &m.files[i]));
		if (rt::exists(path) && !rt::remove(path)) {
			return fail("cannot remove ", path);
		};
	};
	const record = path_of(buf[..], name, "manifest");
	if (!rt::remove(record)) {
		return fail("cannot remove ", record);
	};
	say("removed ", text_of(name));
	const dir = cat(buf[..], registry::ROOT, "/", text_of(name));
	if (!rt::remove(dir)) {
		say("kept ", dir, ", it has other files in it");
	};
	return true;
};

fn repo(url: []u8) bool = {
	if (len(url) == 0) {
		say(text_of(source[..nsource]));
		return true;
	};
	let buf: [http::MAXURL]u8 = [0...];
	const n = http::join(url, [], buf[..]);
	if (n == 0 || n + 1 >= len(buf) || !lib::has_prefix(buf[..n],
			*(&"https://": *[]u8))) {
		return fail("the repository address must start with https://");
	};
	const line = cat(source[..], text_of(buf[..n]),
		if (buf[n - 1] == '/') "\n" else "/\n");
	const b = *(&line: *[]u8);
	if (!conf_dir() || rt::writefile(REPO, b) != len(b)) {
		return fail("cannot write ", REPO);
	};
	if (rt::exists(INDEX)) {
		_ = rt::remove(INDEX);
	};
	rt::print("repository ");
	rt::print(line);
	return true;
};

fn usage() bool = {
	rt::println("usage: bnuy update | search <text> | list | info <name>");
	rt::println("       bnuy install <name> [version] | remove <name> | upgrade");
	rt::println("       bnuy repo list | repo set <https address>");
	return false;
};

fn run(w: [][]u8) bool = {
	const n = len(w);
	if (n == 0) {
		return usage();
	};
	const why = registry::ready();
	if (len(why) > 0) {
		return fail(why);
	};
	load_source();
	const cmd = text_of(w[0]);
	if (cmd == "update" && n == 1) {
		return update();
	};
	if (cmd == "search" && n == 2) {
		return search(w[1]);
	};
	if (cmd == "list" && n == 1) {
		return each_installed(&show);
	};
	if (cmd == "info" && n == 2) {
		return info(w[1]);
	};
	if (cmd == "install" && (n == 2 || n == 3)) {
		return add(w[1], if (n == 3) w[2] else []);
	};
	if (cmd == "remove" && n == 2) {
		return remove(w[1]);
	};
	if (cmd == "upgrade" && n == 1) {
		return load_index() && each_installed(&renew);
	};
	if (cmd == "repo" && n == 2 && eq(w[1], "list")) {
		return repo([]);
	};
	if (cmd == "repo" && n == 3 && eq(w[1], "set")) {
		return repo(w[2]);
	};
	return usage();
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(*(&a: *[]u8), &words);
	if (!run(words[..n])) {
		rt::exit_with(1);
	};
};
