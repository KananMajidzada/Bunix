use lib;
use posix;
use rt;

def MAXEXTPROG: size = 128;
def ARENASZ: size = 65536;
def SCRATCHSZ: size = 1024;
def MAXNAME: size = 32;
def MAXENV: size = 16;
def MAXVAL: size = 64;
def MAXALIAS: size = 16;
def ALIASLEN: size = 128;
def MAXHIST: size = 32;
def HISTLEN: size = 128;
def LINEMAX: size = 128;
def EXPMAX: size = 256;
def MAXDEPTH: size = 16;
def NOFOUND: size = ~0z;

// Storage for unescaping a line and for rewriting a file to append to it.
let arena: [ARENASZ]u8 = [0...];
let scratch: [SCRATCHSZ]u8 = [0...];

let extprog_count: size = 0;
let extprog_names: [MAXEXTPROG][MAXNAME]u8 = [[0...]...];

// The environment the shell keeps for itself. A program started from here
// sees the filesystem but not these: there is nowhere to hand them over.
let env_names: [MAXENV][MAXNAME]u8 = [[0...]...];
let env_vals: [MAXENV][MAXVAL]u8 = [[0...]...];
let env_count: size = 0;

// Aliases: a name and the text it stands for.
let alias_names: [MAXALIAS][MAXNAME]u8 = [[0...]...];
let alias_vals: [MAXALIAS][ALIASLEN]u8 = [[0...]...];
let alias_count: size = 0;

// The commands that have been run, oldest first. The arrow keys walk them.
let hist: [MAXHIST][HISTLEN]u8 = [[0...]...];
let hist_len: [MAXHIST]size = [0...];
let hist_count: size = 0;
let hist_pos: size = 0;

let prevdir: [512]u8 = [0...];
let prevlen: size = 0;

// A stack of directories, for pushd and popd.
def MAXDIRS: size = 16;
let dirstack: [MAXDIRS][512]u8 = [[0...], [0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...],
	[0...], [0...]];
let dirlens: [MAXDIRS]size = [0...];
let ndirs: size = 0;

// a command line with an alias put in it.
let expbuf: [EXPMAX]u8 = [0...];

// $? and what the last command left behind
let last_status: u64 = 0;

// background jobs
type job = struct {
	pid: u64,
	cmd: [48]u8,
	cmdlen: size,
	active: bool,
};
let jobs: [8]job = [job {
	pid = 0, cmd = [0...], cmdlen = 0, active = false,
}...];

// $ expansion writes here, four slots so a sourced line cannot
// overwrite one an outer line is still using
let varbufs: [2048]u8 = [0...];
let varflip: size = 0;

// $((...)) arithmetic state, $(...) capture, and exec leaving the shell
let ae_buf: [256]u8 = [0...];
let ae_src: []u8 = ae_buf[..0];
let ae_at: size = 0;
let ae_bad: bool = false;
let cmdsub_buf: [512]u8 = [0...];
let cmdsub_depth: size = 0;
let exec_exit: bool = false;

// scratch for < and background lines
let inbuf: [512]u8 = [0...];
let bgbuf: [512]u8 = [0...];
let srcline: [256]u8 = [0...];
let source_depth: size = 0;
let source_stop: bool = false;

// A command line with the names that match a pattern put in it, and the
// names themselves on the way.
let globbuf: [EXPMAX]u8 = [0...];
let namesbuf: [EXPMAX]u8 = [0...];

// Paths built while a tree is being walked. There is one for each level, so
// a path being looked at is not overwritten by the one being built below it.
let treepaths: [MAXDEPTH][512]u8 = [[0...], [0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...],
	[0...], [0...]];

// What each command does, whether the shell knows it, and whether it takes
// paths, and so wants a name with a * in it looked for.
type entry = struct {
	name: str,
	help: str,
	builtin: bool,
	paths: bool,
};

const MANUAL: [144]entry = [
	entry { name = "cat", help = "print files", builtin = true , paths = true },
	entry { name = "cd", help = "move to another directory", builtin = true , paths = false },
	entry { name = "pwd", help = "say where this is", builtin = true , paths = false },
	entry { name = "ls", help = "list a directory", builtin = false , paths = true },
	entry { name = "echo", help = "say a line back", builtin = true , paths = false },
	entry { name = "write", help = "write a file, -a to append", builtin = true , paths = true },
	entry { name = "mkdir", help = "make a directory, -p for its parents", builtin = true , paths = true },
	entry { name = "touch", help = "make an empty file", builtin = true , paths = true },
	entry { name = "rm", help = "remove a file, -r for a whole tree", builtin = true , paths = true },
	entry { name = "hd", help = "dump a file in hex", builtin = true , paths = true },
	entry { name = "weave", help = "graft a tree into this namespace: weave src dst", builtin = true , paths = false },
	entry { name = "unweave", help = "take a graft back out: unweave dst", builtin = true , paths = false },
	entry { name = "post", help = "publish a directory under /dock: post name path", builtin = true , paths = false },
	entry { name = "withdraw", help = "take a posted service down: withdraw name", builtin = true , paths = false },
	entry { name = "cc", help = "compile and link a C program", builtin = true , paths = true },
	entry { name = "env", help = "list the environment", builtin = true , paths = false },
	entry { name = "export", help = "set an environment variable", builtin = true , paths = false },
	entry { name = "unset", help = "remove an environment variable", builtin = true , paths = false },
	entry { name = "alias", help = "name a command for something else", builtin = true , paths = false },
	entry { name = "unalias", help = "forget an alias", builtin = true , paths = false },
	entry { name = "history", help = "list the commands that have been run", builtin = true , paths = false },
	entry { name = "which", help = "say where a command is", builtin = true , paths = false },
	entry { name = "man", help = "say what a command does", builtin = true , paths = false },
	entry { name = "uptime", help = "say how long the machine has been up", builtin = true , paths = false },
	entry { name = "date", help = "show the RTC date and time", builtin = true , paths = false },
	entry { name = "free", help = "say how much memory is left", builtin = true , paths = false },
	entry { name = "vol", help = "say or set the sound volume: vol [0-100]", builtin = true , paths = false },
	entry { name = "sleep", help = "wait for a number of seconds", builtin = true , paths = false },
	entry { name = "clear", help = "clear the screen", builtin = true , paths = false },
	entry { name = "true", help = "do nothing, and succeed", builtin = true , paths = false },
	entry { name = "false", help = "do nothing, and fail", builtin = true , paths = false },
	entry { name = "user", help = "start a program of its own", builtin = true , paths = false },
	entry { name = "multi", help = "start three programs at once", builtin = true , paths = false },
	entry { name = "version", help = "say what this is", builtin = true , paths = false },
	entry { name = "panic", help = "show the panic screen on purpose", builtin = true , paths = false },
	entry { name = "fault", help = "force a fault into the panic screen", builtin = true , paths = false },
	entry { name = "help", help = "say what can be done", builtin = true , paths = false },
	entry { name = "tutorial", help = "a walk through the system", builtin = true , paths = false },
	entry { name = "exit", help = "leave the shell", builtin = true , paths = false },
	entry { name = "exec", help = "run a command and leave the shell", builtin = true , paths = false },
	entry { name = "halt", help = "stop the machine", builtin = true , paths = false },
	entry { name = "poweroff", help = "stop the machine", builtin = true , paths = false },
	entry { name = "shutdown", help = "stop the machine", builtin = true , paths = false },
	entry { name = "reboot", help = "restart the machine", builtin = true , paths = false },
	entry { name = "sync", help = "flush disk writes", builtin = true , paths = false },
	entry { name = "sort", help = "sort the lines: -n numbers, -r back, -u one of each", builtin = false , paths = true },
	entry { name = "uniq", help = "drop the lines that repeat", builtin = false , paths = true },
	entry { name = "head", help = "the first lines: -n N or -N", builtin = false , paths = true },
	entry { name = "tail", help = "the last lines: -n N or -N", builtin = false , paths = true },
	entry { name = "tr", help = "translate characters, as in a-z, or -d to drop", builtin = false , paths = true },
	entry { name = "rev", help = "turn the lines of a file around", builtin = false , paths = true },
	entry { name = "seq", help = "print a run of numbers", builtin = false , paths = false },
	entry { name = "expr", help = "do arithmetic", builtin = false , paths = false },
	entry { name = "basename", help = "the last part of a path", builtin = false , paths = false },
	entry { name = "dirname", help = "the directory a path is in", builtin = false , paths = false },
	entry { name = "stat", help = "say what a path is", builtin = false , paths = true },
	entry { name = "du", help = "say how big a tree is", builtin = false , paths = true },
	entry { name = "df", help = "say how much room is left", builtin = false , paths = false },
	entry { name = "test", help = "ask about a path", builtin = false , paths = true },
	entry { name = "find", help = "look for a name in a tree: -name pattern", builtin = false , paths = true },
	entry { name = "tree", help = "print a tree", builtin = false , paths = true },
	entry { name = "wc", help = "count lines, words and bytes: -l -w -c", builtin = false , paths = true },
	entry { name = "grep", help = "print lines holding a pattern: -i -v -n -c", builtin = false , paths = true },
	entry { name = "cp", help = "copy: -r a tree, or many files to a directory", builtin = false , paths = true },
	entry { name = "mv", help = "move a file", builtin = false , paths = true },
	entry { name = "nl", help = "number the lines of a file", builtin = false , paths = true },
	entry { name = "cut", help = "take parts of each line", builtin = false , paths = true },
	entry { name = "paste", help = "put files side by side", builtin = false , paths = true },
	entry { name = "comm", help = "three columns of two sorted files: -1 -2 -3", builtin = false , paths = true },
	entry { name = "diff", help = "what is different between two files", builtin = false , paths = true },
	entry { name = "od", help = "dump a file in octal and hex", builtin = false , paths = true },
	entry { name = "strings", help = "the printable parts of a file", builtin = false , paths = true },
	entry { name = "cksum", help = "a checksum of a file", builtin = false , paths = true },
	entry { name = "file", help = "say what a file is", builtin = false , paths = true },
	entry { name = "uname", help = "the machine this is", builtin = false , paths = false },
	entry { name = "id", help = "which process this is", builtin = false , paths = false },
	entry { name = "split", help = "split a file into pieces: -l lines, a name", builtin = false , paths = true },
	entry { name = "ps", help = "the processes that are running", builtin = false , paths = false },
	entry { name = "kill", help = "stop a process", builtin = false , paths = false },
	entry { name = "top", help = "a live process view; q quits, k kills", builtin = false , paths = false },
	entry { name = "theme", help = "show or set desktop colors", builtin = false , paths = false },
	entry { name = "wm", help = "desktop with floating windows, right-click for the menu", builtin = false , paths = false },
	entry { name = "bao", help = "the bao tiling desktop: wm bao or wm:bao", builtin = false , paths = false },
	entry { name = "install", help = "put Bunix on a disk", builtin = false , paths = false },
	entry { name = "fsck", help = "check the disk filesystem: --fix to repair", builtin = false , paths = false },
	entry { name = "hello", help = "say hello from a program of its own", builtin = false , paths = false },
	entry { name = "mei", help = "an editor: ^S save, ^X save+quit, ^Q quit", builtin = false , paths = false },
	entry { name = "tcc", help = "the C compiler that cc drives", builtin = false , paths = false },
	entry { name = "test_c", help = "test the C runtime", builtin = false , paths = false },
	entry { name = "type", help = "say what a command is", builtin = true , paths = false },
	entry { name = "pushd", help = "remember a directory and move", builtin = true , paths = true },
	entry { name = "popd", help = "go back to a remembered directory", builtin = true , paths = false },
	entry { name = "source", help = "run the lines in a file", builtin = true , paths = true },
	entry { name = "jobs", help = "list background jobs", builtin = true , paths = false },
	entry { name = "fg", help = "bring a background job forward", builtin = true , paths = false },
	entry { name = "bg", help = "start a job in the background", builtin = true , paths = false },
	entry { name = "wait", help = "wait for a job or a pid", builtin = true , paths = false },
	entry { name = "sed", help = "edit lines streamingly: sed script file", builtin = false , paths = true },
	entry { name = "dd", help = "copy blocks: dd if=f of=g bs=n count=n", builtin = false , paths = true },
	entry { name = "cmp", help = "say if two files differ", builtin = false , paths = true },
	entry { name = "tee", help = "copy input to files and the screen", builtin = false , paths = true },
	entry { name = "printf", help = "formatted output", builtin = false , paths = false },
	entry { name = "time", help = "run a command and time it", builtin = false , paths = false },
	entry { name = "pgrep", help = "find pids by command name", builtin = false , paths = false },
	entry { name = "killall", help = "signal processes by name", builtin = false , paths = false },
	entry { name = "watch", help = "run a command again and again", builtin = false , paths = false },
	entry { name = "less", help = "read a file a page at a time", builtin = false , paths = true },
	entry { name = "cal", help = "a calendar month", builtin = false , paths = false },
	entry { name = "calc", help = "evaluate arithmetic", builtin = false , paths = false },
	entry { name = "play", help = "play a wav file", builtin = false , paths = true },
	entry { name = "view", help = "show a ppm or bmp picture", builtin = false , paths = true },
	entry { name = "snap", help = "save the screen to a ppm file", builtin = false , paths = true },
	entry { name = "pack", help = "put files into one archive", builtin = false , paths = true },
	entry { name = "unpack", help = "take an archive apart", builtin = false , paths = true },
	entry { name = "snake", help = "a small game; arrows or wasd, q quits", builtin = false , paths = false },
	entry { name = "chmod", help = "set file mode bits", builtin = false , paths = true },
	entry { name = "chown", help = "set file owner id", builtin = false , paths = true },
	entry { name = "ln", help = "ln -s target link: make a symbolic link", builtin = false , paths = true },
	entry { name = "yes", help = "print a line forever", builtin = false , paths = false },
	entry { name = "tac", help = "print a file backwards, line by line", builtin = false , paths = true },
	entry { name = "expand", help = "tabs to spaces: -t n the width", builtin = false , paths = true },
	entry { name = "fold", help = "wrap long lines: -w n the width", builtin = false , paths = true },
	entry { name = "base64", help = "base64 a file, -d to decode", builtin = false , paths = true },
	entry { name = "sleep", help = "wait for seconds", builtin = false , paths = false },
	entry { name = "true", help = "succeed, doing nothing", builtin = false , paths = false },
	entry { name = "false", help = "fail, doing nothing", builtin = false , paths = false },
	entry { name = "pwd", help = "say where this is", builtin = false , paths = false },
	entry { name = "echo", help = "say a line back", builtin = false , paths = false },
	entry { name = "hostname", help = "print this machine name", builtin = false , paths = false },
	entry { name = "whoami", help = "print who is running things", builtin = false , paths = false },
	entry { name = "mktemp", help = "make a fresh empty file in /tmp", builtin = false , paths = false },
	entry { name = "truncate", help = "set a file size: -s n file", builtin = false , paths = true },
	entry { name = "xargs", help = "run a command with words from the input", builtin = false , paths = true },
	entry { name = "ifconfig", help = "show or set the network address", builtin = false , paths = false },
	entry { name = "ping", help = "ICMP echo to a host: ping [-c n] host", builtin = false , paths = false },
	entry { name = "route", help = "show the default route", builtin = false , paths = false },
	entry { name = "netstat", help = "show the network sockets", builtin = false , paths = false },
	entry { name = "nc", help = "copy between the keyboard and a socket", builtin = false , paths = false },
	entry { name = "httpget", help = "fetch a page: httpget [-o file] <url>", builtin = false , paths = false },
	entry { name = "nslookup", help = "look up a host name", builtin = false , paths = false },
	entry { name = "dhcp", help = "ask a DHCP server for an address", builtin = false , paths = false },
	entry { name = "www", help = "a text web browser: www <url>", builtin = false , paths = false },
	entry { name = "bnuy", help = "install programs: bnuy install <name>", builtin = false , paths = false },
	entry { name = "abaco", help = "graphical web browser: abaco [url]", builtin = false , paths = false },
];

fn load_bin() void = {
	let buf: [2048]u8 = [0...];
	const n = rt::readdir("/bin", buf[..]);
	if (n == 0) {
		return;
	};
	let start = 0z;
	for (let i = 0z; i <= n; i += 1) {
		if (i == n || buf[i] == ('\n': u8)) {
			const l = i - start;
			if (l > 0 && l < MAXNAME && extprog_count < MAXEXTPROG) {
				for (let j = 0z; j < l; j += 1) {
					extprog_names[extprog_count][j] = buf[start + j];
				};
				extprog_names[extprog_count][l] = 0;
				extprog_count += 1;
			};
			start = i + 1;
		};
	};
};

fn is_extprog(cmd: []u8) bool = {
	for (let i = 0z; i < extprog_count; i += 1) {
		let ok = true;
		for (let j = 0z; j < len(cmd); j += 1) {
			if (extprog_names[i][j] != cmd[j]) {
				ok = false;
				break;
			};
		};
		if (ok && extprog_names[i][len(cmd)] == 0) {
			return true;
		};
	};
	return false;
};

let appbuf: [80]u8 = [0...];

fn app_path(cmd: []u8) str = {
	const dir = *(&"/mnt/apps/": *[]u8);
	if (len(cmd) == 0 || len(dir) + 2 * len(cmd) + 1 > len(appbuf)) {
		return "";
	};
	let n = 0z;
	const parts = [dir, cmd, *(&"/": *[]u8), cmd];
	for (let i = 0z; i < len(parts); i += 1) {
		appbuf[n..n + len(parts[i])] = parts[i][..];
		n += len(parts[i]);
	};
	const path = appbuf[..n];
	return if (rt::exists(*(&path: *str)) && !rt::isdir(*(&path: *str)))
		*(&path: *str) else "";
};

export @symbol("main") fn main() void = {
	const a = rt::arg();
	if (len(a) == 0) {
		rt::println("usage: cat <path>");
		return;
	};

	if (rt::strcmp(a, "/heap")) {
		let b: []u8 = [];
		for (let i = 0z; i < 8; i += 1) {
			append(b, ('A': u8) + (i: u8))!;
		};
		rt::print("heap: ");
		rt::write(b);
		rt::println("");
		free(b);
		return;
	};

	if (rt::strcmp(a, "/bad")) {
		rt::println("touching supervisor memory");
		const addr = 0x100000: uintptr;
		const p = addr: *u64;
		*p = 1;
		rt::println("should not reach here");
		return;
	};

	if (rt::strcmp(a, "/cons")) {
		const s: str = "written through /dev/cons\n";
		_ = rt::writefile("/dev/cons", *(&s: *[]u8));
		return;
	};

	if (rt::strcmp(a, "/note")) {
		const s: str = "a note from a user process\n";
		_ = rt::writefile("/dev/note", *(&s: *[]u8));
		let out: [256]u8 = [0...];
		const k = rt::readfile("/dev/note", out[..]);
		rt::print("note: ");
		rt::write(out[..k]);
		return;
	};

	if (rt::strcmp(a, "/ns")) {
		rt::println("namespace view of / :");
		let out: [256]u8 = [0...];
		let k = rt::readfile("/", out[..]);
		rt::write(out[..k]);
		const marker: str = "sealed with a private marker\n";
		_ = rt::create("/pp");
		_ = rt::writefile("/pp", *(&marker: *[]u8));
		k = rt::readfile("/pp", out[..]);
		rt::print("read back: ");
		rt::write(out[..k]);
		k = rt::readfile("/hello", out[..]);
		rt::print("shared /hello bytes: ");
		rt::printnum(k: u64);
		rt::println("");
		k = rt::readfile("/proc/self", out[..]);
		rt::print("this process: ");
		rt::write(out[..k]);
		return;
	};

	if (rt::strcmp(a, "/disk")) {
		let out: [512]u8 = [0...];
		const k = rt::readfile("/dev/disk", out[..]);
		rt::print("sector 0 holds ");
		rt::printnum(k: u64);
		rt::print(" bytes: ");
		let n = 0z;
		for (n < k && out[n] != ('\n': u8) && out[n] != 0) {
			rt::putc(out[n]);
			n += 1;
		};
		rt::println("");
		return;
	};

	if (starts(a, "/spin ")) {
		for (let i = 0u64; i < 4; i += 1) {
			rt::print(a);
			rt::print(" step ");
			rt::printnum(i);
			rt::println("");
			for (let j = 0u64; j < 4000000; j += 1) {
				void;
			};
		};
		return;
	};

	if (rt::strcmp(a, "/sh")) {
		rt::println("bunix user shell, type 'help'");
		load_bin();
		shell();
		return;
	};

	let buf: [256]u8 = [0...];
	const n = rt::readfile(a, buf[..]);
	if (n == 0) {
		rt::print("cat: cannot read ");
		rt::println(a);
		return;
	};
	rt::write(buf[..n]);
};

fn shell() void = {
	// rc runs once at startup, if there is one
	if (rt::exists("/usr/etc/rc")) {
		run_source_file("/usr/etc/rc");
	};
	source_stop = false;
	for (true) {
		reap_jobs(true);
		source_stop = false;
		rt::print("ush> ");
		let lb: [LINEMAX]u8 = [0...];
		const n = read_line(lb[..]);
		if (n == 0) {
			continue;
		};
		if (!run_line(lb[..n])) {
			break;
		};
	};
};

type redirect = struct {
	mark: size,
	add: bool,
};

fn find_redirect(line: []u8, r: *redirect) bool = {
	r.mark = 0;
	r.add = false;
	let quote = 0u8;
	for (let i = 0z; i < len(line); i += 1) {
		const c = line[i];
		if (quote != 0) {
			if (c == quote) {
				quote = 0;
			};
			continue;
		};
		if (c == ('"': u8) || c == ('\'': u8)) {
			quote = c;
			continue;
		};
		if (c == ('>': u8)) {
			r.mark = i;
			r.add = i + 1 < len(line) && line[i + 1] == ('>': u8);
			return true;
		};
	};
	return false;
};

fn strip_quotes(word: str) str = {
	const b = *(&word: *[]u8);
	if (len(b) >= 2) {
		if ((b[0] == ('"': u8) && b[len(b) - 1] == ('"': u8))
				|| (b[0] == 39 && b[len(b) - 1] == 39)) {
			return *(&b[1..len(b) - 1]: *str);
		};
	};
	return word;
};

fn run_line(line: []u8) bool = {
	if (source_depth == 0) {
		hist_add(line);
	};
	const expanded = expand_alias(line);
	const withvars = expand_vars(expanded);
	return run_chain(withvars, 0);
};

// ; runs the next bit anyway, && only after success, || only after failure
fn run_chain(line: []u8, op: size) bool = {
	let at = 0z;
	let kind = 0z;
	let oplen = 0z;
	find_chain_op(line, &at, &kind, &oplen);
	const seg = if (kind == 0) line else line[..at];
	const go = op == 0 || (op == 1 && last_status == 0)
		|| (op == 2 && last_status != 0);
	if (go) {
		const t = trim_slice(seg);
		if (len(t) > 0 && !run_segment(t)) {
			return false;
		};
		if (source_stop) {
			return true;
		};
	};
	if (kind == 0) {
		return true;
	};
	const nextop = if (kind == 3) 0z else kind;
	return run_chain(line[at + oplen..], nextop);
};

// first ; or && or || outside quotes. kind: 1 &&, 2 ||, 3 ;
fn find_chain_op(line: []u8, at: *size, kind: *size, oplen: *size) void = {
	*at = 0;
	*kind = 0;
	*oplen = 0;
	let quote = 0u8;
	for (let i = 0z; i < len(line); i += 1) {
		const c = line[i];
		if (quote != 0) {
			if (c == quote) {
				quote = 0;
			};
			continue;
		};
		if (c == ('"': u8) || c == ('\'': u8)) {
			quote = c;
			continue;
		};
		if (c == (';': u8)) {
			*at = i;
			*kind = 3;
			*oplen = 1;
			return;
		};
		if (i + 1 < len(line) && line[i + 1] == c
				&& (c == ('&': u8) || c == ('|': u8))) {
			*at = i;
			*kind = if (c == ('&': u8)) 1 else 2;
			*oplen = 2;
			return;
		};
	};
};

// a lone & puts the left side in the background
fn run_segment(seg: []u8) bool = {
	const amp = find_single_amp(seg);
	if (amp == NOBAR) {
		return run_pipe(seg, seg[0..0], 0);
	};
	const left = trim_slice(seg[..amp]);
	if (len(left) > 0) {
		run_background(left);
	};
	const right = trim_slice(seg[amp + 1..]);
	if (len(right) == 0) {
		return true;
	};
	return run_segment(right);
};

fn find_single_amp(line: []u8) size = {
	let quote = 0u8;
	for (let i = 0z; i < len(line); i += 1) {
		const c = line[i];
		if (quote != 0) {
			if (c == quote) {
				quote = 0;
			};
			continue;
		};
		if (c == ('"': u8) || c == ('\'': u8)) {
			quote = c;
			continue;
		};
		if (c == ('&': u8)) {
			if (i + 1 < len(line) && line[i + 1] == ('&': u8)) {
				i += 1;
				continue;
			};
			return i;
		};
	};
	return NOBAR;
};

fn trim_slice(b: []u8) []u8 = {
	let s = 0z;
	let e = len(b);
	for (s < e && (b[s] == (' ': u8) || b[s] == ('\t': u8))) {
		s += 1;
	};
	for (e > s && (b[e - 1] == (' ': u8) || b[e - 1] == ('\t': u8))) {
		e -= 1;
	};
	return b[s..e];
};

fn env_val(name: []u8) []u8 = {
	for (let i = 0z; i < env_count; i += 1) {
		if (eqname(env_names[i][..], name)) {
			return env_vals[i][..namelen(env_vals[i][..])];
		};
	};
	return name[0..0];
};

// $NAME from the env, $? last status. single quotes stop it.
fn expand_vars(line: []u8) []u8 = {
	const base = varflip * 512;
	varflip += 1;
	if (varflip >= 4) {
		varflip = 0;
	};
	let n = 0z;
	let quote = 0u8;
	let i = 0z;
	for (i < len(line)) {
		const c = line[i];
		if (quote == ('\'': u8)) {
			if (n < 512) {
				varbufs[base + n] = c;
				n += 1;
			};
			if (c == ('\'': u8)) {
				quote = 0;
			};
			i += 1;
			continue;
		};
		if (c == ('\'': u8) && quote == 0) {
			quote = ('\'': u8);
			if (n < 512) {
				varbufs[base + n] = c;
				n += 1;
			};
			i += 1;
			continue;
		};
		if (c == ('"': u8)) {
			quote = if (quote == ('"': u8)) 0 else ('"': u8);
			if (n < 512) {
				varbufs[base + n] = c;
				n += 1;
			};
			i += 1;
			continue;
		};
		if (c == ('$': u8)) {
			if (i + 1 < len(line) && line[i + 1] == ('(': u8)) {
				if (i + 2 < len(line) && line[i + 2] == ('(': u8)) {
					// $(( expr ))
					let j = i + 3;
					let depth = 0z;
					let end = len(line);
					let found = false;
					for (j < len(line)) {
						const d = line[j];
						if (d == ('(': u8)) {
							depth += 1;
						} else if (d == (')': u8)) {
							if (depth == 0) {
								if (j + 1 < len(line)
										&& line[j + 1] == (')': u8)) {
									end = j;
									found = true;
								};
								break;
							};
							depth -= 1;
						};
						j += 1;
					};
					if (found) {
						const v = ae_eval(line[i + 3..end]);
						n = put_signed_at(varbufs[base..], n, v);
						i = end + 2;
						continue;
					};
				} else {
					// $( cmd )
					let depth = 1z;
					let j = i + 2;
					let end = len(line);
					let found = false;
					let q = 0u8;
					for (j < len(line)) {
						const d = line[j];
						if (q != 0) {
							if (d == q) {
								q = 0;
							};
						} else if (d == ('"': u8) || d == ('\'': u8)) {
							q = d;
						} else if (d == ('(': u8)) {
							depth += 1;
						} else if (d == (')': u8)) {
							depth -= 1;
							if (depth == 0) {
								end = j;
								found = true;
								break;
							};
						};
						j += 1;
					};
					if (found) {
						const got = cmd_subst(line[i + 2..end]);
						for (let k = 0z; k < len(got) && n < 512; k += 1) {
							varbufs[base + n] = got[k];
							n += 1;
						};
						i = end + 1;
						continue;
					};
				};
			};
			if (i + 1 < len(line) && line[i + 1] == ('{': u8)) {
				// ${NAME} and ${NAME:-word}
				let j = i + 2;
				for (j < len(line) && line[j] != ('}': u8)) {
					j += 1;
				};
				if (j < len(line)) {
					const inside = line[i + 2..j];
					let cut = len(inside);
					let defmode = false;
					for (let k = 0z; k + 1 < len(inside); k += 1) {
						if (inside[k] == (':': u8)
								&& inside[k + 1] == ('-': u8)) {
							cut = k;
							defmode = true;
							break;
						};
					};
					const val = env_val(inside[..cut]);
					let emit = val;
					if (defmode && len(val) == 0) {
						emit = inside[cut + 2..];
					};
					for (let k = 0z; k < len(emit) && n < 512; k += 1) {
						varbufs[base + n] = emit[k];
						n += 1;
					};
					i = j + 1;
					continue;
				};
			};
			if (i + 1 < len(line) && line[i + 1] == ('?': u8)) {
				n = put_num_at(varbufs[base..], n, last_status);
				i += 2;
				continue;
			};
			let j = i + 1;
			for (j < len(line) && is_name_char(line[j])) {
				j += 1;
			};
			if (j > i + 1) {
				const val = env_val(line[i + 1..j]);
				for (let k = 0z; k < len(val) && n < 512; k += 1) {
					varbufs[base + n] = val[k];
					n += 1;
				};
				i = j;
				continue;
			};
		};
		if (quote == 0 && c == ('{': u8)) {
			const bend = brace_expand(line, i, varbufs[base..], &n);
			if (bend != ~0z) {
				i = bend;
				continue;
			};
		};
		if (n < 512) {
			varbufs[base + n] = c;
			n += 1;
		};
		i += 1;
	};
	return varbufs[base..base + n];
};

fn is_name_char(c: u8) bool = {
	return (c >= ('0': u8) && c <= ('9': u8))
		|| (c >= ('a': u8) && c <= ('z': u8))
		|| (c >= ('A': u8) && c <= ('Z': u8)) || c == ('_': u8);
};

fn put_num_at(buf: []u8, at: size, v: u64) size = {
	let tmp: [20]u8 = [0...];
	let i = len(tmp);
	let n = v;
	if (n == 0) {
		i -= 1;
		tmp[i] = '0': u8;
	};
	for (n > 0) {
		i -= 1;
		tmp[i] = ((n % 10): u8) + ('0': u8);
		n /= 10;
	};
	let m = at;
	for (let j = i; j < len(tmp) && m < len(buf); j += 1) {
		buf[m] = tmp[j];
		m += 1;
	};
	return m;
};

fn put_signed_at(buf: []u8, at: size, v: i64) size = {
	let n = at;
	if (v < 0 && n < len(buf)) {
		buf[n] = ('-': u8);
		n += 1;
	};
	const mag: u64 = if (v < 0) ((-v): u64) else (v: u64);
	return put_num_at(buf, n, mag);
};

fn is_name_start(c: u8) bool = {
	return (c >= ('a': u8) && c <= ('z': u8))
		|| (c >= ('A': u8) && c <= ('Z': u8)) || c == ('_': u8);
};

fn parse_int_slice(s: []u8, ok: *bool) i64 = {
	*ok = false;
	if (len(s) == 0) {
		return 0;
	};
	let i = 0z;
	let neg = false;
	if (s[0] == ('-': u8)) {
		neg = true;
		i = 1;
		if (len(s) == 1) {
			return 0;
		};
	};
	let v: i64 = 0;
	for (i < len(s)) {
		const d = s[i];
		if (d < ('0': u8) || d > ('9': u8)) {
			return 0;
		};
		v = v * 10 + ((d - ('0': u8)): i64);
		i += 1;
	};
	*ok = true;
	if (neg) {
		return -v;
	};
	return v;
};

// $((expr)): integers, + - * / %, comparisons, **, assignments, variables
fn ae_eval(src: []u8) i64 = {
	ae_src = src;
	ae_at = 0;
	ae_bad = false;
	const v = ae_assign();
	ae_skip();
	if (ae_at != len(ae_src)) {
		ae_bad = true;
	};
	if (ae_bad) {
		return 0;
	};
	return v;
};

fn ae_skip() void = {
	for (ae_at < len(ae_src)
			&& (ae_src[ae_at] == (' ': u8) || ae_src[ae_at] == ('\t': u8))) {
		ae_at += 1;
	};
};

fn ae_assign() i64 = {
	ae_skip();
	const save = ae_at;
	if (ae_at < len(ae_src) && is_name_start(ae_src[ae_at])) {
		let j = ae_at;
		for (j < len(ae_src) && is_name_char(ae_src[j])) {
			j += 1;
		};
		let k = j;
		for (k < len(ae_src)
				&& (ae_src[k] == (' ': u8) || ae_src[k] == ('\t': u8))) {
			k += 1;
		};
		let aop = 0u8;
		let oplen = 0z;
		if (k < len(ae_src)) {
			const oc = ae_src[k];
			if (oc == ('=': u8)
					&& !(k + 1 < len(ae_src) && ae_src[k + 1] == ('=': u8))) {
				aop = ('=': u8);
				oplen = 1;
			} else if ((oc == ('+': u8) || oc == ('-': u8)
					|| oc == ('*': u8) || oc == ('/': u8)
					|| oc == ('%': u8)) && k + 1 < len(ae_src)
					&& ae_src[k + 1] == ('=': u8)) {
				aop = oc;
				oplen = 2;
			};
		};
		if (aop != 0) {
			const name = ae_src[ae_at..j];
			const old = ae_val_int(env_val(name));
			ae_at = k + oplen;
			let v = ae_assign();
			if (aop == ('+': u8)) {
				v = old + v;
			} else if (aop == ('-': u8)) {
				v = old - v;
			} else if (aop == ('*': u8)) {
				v = old * v;
			} else if (aop == ('/': u8)) {
				if (v == 0) {
					ae_bad = true;
				};
				v = if (v == 0) 0 else old / v;
			} else if (aop == ('%': u8)) {
				if (v == 0) {
					ae_bad = true;
				};
				v = if (v == 0) 0 else old % v;
			};
			let nb: [24]u8 = [0...];
			const m = put_signed_at(nb[..], 0, v);
			env_set(name, nb[..m]);
			return v;
		};
		ae_at = save;
	};
	return ae_cmp();
};

fn ae_cmp() i64 = {
	let v = ae_add();
	for (true) {
		ae_skip();
		if (ae_at >= len(ae_src)) {
			break;
		};
		const c = ae_src[ae_at];
		const c2 = if (ae_at + 1 < len(ae_src)) ae_src[ae_at + 1] else 0u8;
		let op = 0;
		if (c == ('=': u8) && c2 == ('=': u8)) {
			op = 1;
			ae_at += 2;
		} else if (c == ('!': u8) && c2 == ('=': u8)) {
			op = 2;
			ae_at += 2;
		} else if (c == ('<': u8) && c2 == ('=': u8)) {
			op = 5;
			ae_at += 2;
		} else if (c == ('>': u8) && c2 == ('=': u8)) {
			op = 6;
			ae_at += 2;
		} else if (c == ('<': u8)) {
			op = 3;
			ae_at += 1;
		} else if (c == ('>': u8)) {
			op = 4;
			ae_at += 1;
		} else {
			break;
		};
		const r = ae_add();
		if (op == 1) {
			v = if (v == r) 1 else 0;
		} else if (op == 2) {
			v = if (v != r) 1 else 0;
		} else if (op == 3) {
			v = if (v < r) 1 else 0;
		} else if (op == 4) {
			v = if (v > r) 1 else 0;
		} else if (op == 5) {
			v = if (v <= r) 1 else 0;
		} else {
			v = if (v >= r) 1 else 0;
		};
	};
	return v;
};

fn ae_add() i64 = {
	let v = ae_mul();
	for (true) {
		ae_skip();
		if (ae_at >= len(ae_src)) {
			break;
		};
		const c = ae_src[ae_at];
		if (c == ('+': u8)) {
			ae_at += 1;
			v += ae_mul();
		} else if (c == ('-': u8)) {
			ae_at += 1;
			v -= ae_mul();
		} else {
			break;
		};
	};
	return v;
};

fn ae_mul() i64 = {
	let v = ae_pow();
	for (true) {
		ae_skip();
		if (ae_at >= len(ae_src)) {
			break;
		};
		const c = ae_src[ae_at];
		if (c == ('*': u8)) {
			if (ae_at + 1 < len(ae_src) && ae_src[ae_at + 1] == ('*': u8)) {
				break;
			};
			ae_at += 1;
			v *= ae_pow();
		} else if (c == ('/': u8)) {
			ae_at += 1;
			const r = ae_pow();
			if (r == 0) {
				ae_bad = true;
			} else {
				v /= r;
			};
		} else if (c == ('%': u8)) {
			ae_at += 1;
			const r = ae_pow();
			if (r == 0) {
				ae_bad = true;
			} else {
				v %= r;
			};
		} else {
			break;
		};
	};
	return v;
};

fn ae_pow() i64 = {
	let v = ae_unary();
	ae_skip();
	if (ae_at + 1 < len(ae_src) && ae_src[ae_at] == ('*': u8)
			&& ae_src[ae_at + 1] == ('*': u8)) {
		ae_at += 2;
		const e = ae_pow();
		if (e < 0) {
			return 0;
		};
		let r: i64 = 1;
		let k = 0u64;
		for (k < (e: u64)) {
			r *= v;
			k += 1;
		};
		return r;
	};
	return v;
};

fn ae_unary() i64 = {
	ae_skip();
	if (ae_at < len(ae_src)) {
		const c = ae_src[ae_at];
		if (c == ('-': u8)) {
			ae_at += 1;
			return -ae_unary();
		};
		if (c == ('+': u8)) {
			ae_at += 1;
			return ae_unary();
		};
		if (c == ('!': u8)) {
			ae_at += 1;
			const v = ae_unary();
			return if (v == 0) 1 else 0;
		};
	};
	return ae_atom();
};

fn ae_val_int(s: []u8) i64 = {
	let i = 0z;
	let neg = false;
	if (i < len(s) && s[i] == ('-': u8)) {
		neg = true;
		i += 1;
	};
	let v: i64 = 0;
	let any = false;
	for (i < len(s)) {
		const d = s[i];
		if (d >= ('0': u8) && d <= ('9': u8)) {
			v = v * 10 + ((d - ('0': u8)): i64);
			any = true;
			i += 1;
		} else {
			break;
		};
	};
	if (!any) {
		return 0;
	};
	if (neg) {
		return -v;
	};
	return v;
};

fn ae_atom() i64 = {
	ae_skip();
	if (ae_at >= len(ae_src)) {
		ae_bad = true;
		return 0;
	};
	const c = ae_src[ae_at];
	if (c == ('(': u8)) {
		ae_at += 1;
		const v = ae_assign();
		ae_skip();
		if (ae_at < len(ae_src) && ae_src[ae_at] == (')': u8)) {
			ae_at += 1;
		} else {
			ae_bad = true;
		};
		return v;
	};
	if (c == ('$': u8)) {
		ae_at += 1;
		if (ae_at < len(ae_src) && ae_src[ae_at] == ('?': u8)) {
			ae_at += 1;
			return (last_status: i64);
		};
		let j = ae_at;
		for (j < len(ae_src) && is_name_char(ae_src[j])) {
			j += 1;
		};
		if (j == ae_at) {
			ae_bad = true;
			return 0;
		};
		const val = env_val(ae_src[ae_at..j]);
		ae_at = j;
		return ae_val_int(val);
	};
	if (is_name_start(c)) {
		let j = ae_at;
		for (j < len(ae_src) && is_name_char(ae_src[j])) {
			j += 1;
		};
		const val = env_val(ae_src[ae_at..j]);
		ae_at = j;
		return ae_val_int(val);
	};
	if (c >= ('0': u8) && c <= ('9': u8)) {
		if (c == ('0': u8) && ae_at + 1 < len(ae_src)
				&& (ae_src[ae_at + 1] == ('x': u8)
					|| ae_src[ae_at + 1] == ('X': u8))) {
			ae_at += 2;
			let v: i64 = 0;
			let any = false;
			for (ae_at < len(ae_src)) {
				const d = ae_src[ae_at];
				let dig: i64 = -1;
				if (d >= ('0': u8) && d <= ('9': u8)) {
					dig = ((d - ('0': u8)): i64);
				} else if (d >= ('a': u8) && d <= ('f': u8)) {
					dig = ((d - ('a': u8)): i64) + 10;
				} else if (d >= ('A': u8) && d <= ('F': u8)) {
					dig = ((d - ('A': u8)): i64) + 10;
				} else {
					break;
				};
				v = v * 16 + dig;
				any = true;
				ae_at += 1;
			};
			if (!any) {
				ae_bad = true;
			};
			return v;
		};
		let v: i64 = 0;
		for (ae_at < len(ae_src) && ae_src[ae_at] >= ('0': u8)
				&& ae_src[ae_at] <= ('9': u8)) {
			v = v * 10 + ((ae_src[ae_at] - ('0': u8)): i64);
			ae_at += 1;
		};
		return v;
	};
	ae_bad = true;
	ae_at += 1;
	return 0;
};

// $(cmd): run cmd with output to a temp file, read it back without the
// trailing newlines, inner newlines become spaces
fn cmd_subst(inner: []u8) []u8 = {
	if (cmdsub_depth >= 2) {
		return cmdsub_buf[..0];
	};
	cmdsub_depth += 1;
	let got: []u8 = cmdsub_buf[..0];
	if (rt::redirect("/tmp/.cmdsub", false)) {
		source_depth += 1;
		_ = run_line(inner);
		source_depth -= 1;
		rt::redirect("", false);
		const k = rt::readfile("/tmp/.cmdsub", cmdsub_buf[..]);
		let e = k;
		for (e > 0 && cmdsub_buf[e - 1] == ('\n': u8)) {
			e -= 1;
		};
		for (let i = 0z; i < e; i += 1) {
			if (cmdsub_buf[i] == ('\n': u8)
					|| cmdsub_buf[i] == ('\r': u8)) {
				cmdsub_buf[i] = (' ': u8);
			};
		};
		got = cmdsub_buf[..e];
	};
	cmdsub_depth -= 1;
	return got;
};

// {a,b} and {1..9}/{a..z} in one word: rewrites the word already in out
// as the choices separated by spaces. ~0z when this is not a brace.
fn brace_expand(line: []u8, at: size, out: []u8, pn: *size) size = {
	let close = at + 1;
	for (close < len(line)) {
		const d = line[close];
		if (d == ('{': u8) || d == (' ': u8) || d == ('\t': u8)) {
			return ~0z;
		};
		if (d == ('}': u8)) {
			break;
		};
		close += 1;
	};
	if (close >= len(line) || close == at + 1) {
		return ~0z;
	};
	const inside = line[at + 1..close];
	let alts: [64][]u8 = [[]...];
	let gen: [64][24]u8 = [[0...]...];
	let ngen = 0z;
	let nalt = 0z;
	let has_comma = false;
	for (let i = 0z; i < len(inside); i += 1) {
		if (inside[i] == (',': u8)) {
			has_comma = true;
			break;
		};
	};
	if (has_comma) {
		let start = 0z;
		for (let i = 0z; i <= len(inside); i += 1) {
			if (i == len(inside) || inside[i] == (',': u8)) {
				if (nalt < len(alts)) {
					alts[nalt] = inside[start..i];
					nalt += 1;
				};
				start = i + 1;
			};
		};
	} else {
		let dots = ~0z;
		for (let i = 0z; i + 1 < len(inside); i += 1) {
			if (inside[i] == ('.': u8) && inside[i + 1] == ('.': u8)) {
				dots = i;
				break;
			};
		};
		if (dots == ~0z) {
			return ~0z;
		};
		const lo_s = inside[..dots];
		const hi_s = inside[dots + 2..];
		let lo_ok = false;
		let hi_ok = false;
		const lo = parse_int_slice(lo_s, &lo_ok);
		const hi = parse_int_slice(hi_s, &hi_ok);
		if (lo_ok && hi_ok) {
			let width = 0z;
			if (len(lo_s) > width) {
				width = len(lo_s);
			};
			if (len(hi_s) > width) {
				width = len(hi_s);
			};
			let padded = false;
			if ((len(lo_s) > 1 && lo_s[0] == ('0': u8))
					|| (len(hi_s) > 1 && hi_s[0] == ('0': u8))) {
				padded = true;
			};
			let v = lo;
			for (true) {
				if (ngen >= 64) {
					break;
				};
				let m = 0z;
				let neg = false;
				let mag = v;
				if (v < 0) {
					neg = true;
					mag = -v;
				};
				let tmp: [20]u8 = [0...];
				let ti = len(tmp);
				let x = mag;
				if (x == 0) {
					ti -= 1;
					tmp[ti] = ('0': u8);
				};
				for (x > 0) {
					ti -= 1;
					tmp[ti] = ((x % 10): u8) + ('0': u8);
					x /= 10;
				};
				const digits = len(tmp) - ti;
				if (neg && m < len(gen[ngen])) {
					gen[ngen][m] = ('-': u8);
					m += 1;
				};
				let want = digits;
				if (padded && width > want) {
					want = width;
				};
				for (let z = digits; z < want && m < len(gen[ngen]); z += 1) {
					gen[ngen][m] = ('0': u8);
					m += 1;
				};
				for (let z = ti; z < len(tmp) && m < len(gen[ngen]); z += 1) {
					gen[ngen][m] = tmp[z];
					m += 1;
				};
				alts[nalt] = gen[ngen][..m];
				nalt += 1;
				ngen += 1;
				if (v == hi) {
					break;
				};
				if (lo <= hi) {
					v += 1;
				} else {
					v -= 1;
				};
			};
		} else if (len(lo_s) == 1 && len(hi_s) == 1) {
			let v = lo_s[0];
			const hi_c = hi_s[0];
			for (true) {
				if (ngen >= 64) {
					break;
				};
				gen[ngen][0] = v;
				alts[nalt] = gen[ngen][..1];
				nalt += 1;
				ngen += 1;
				if (v == hi_c) {
					break;
				};
				if (lo_s[0] <= hi_c) {
					v += 1;
				} else {
					v -= 1;
				};
			};
		} else {
			return ~0z;
		};
	};
	if (nalt == 0) {
		return ~0z;
	};
	let wend = close + 1;
	let q = 0u8;
	for (wend < len(line)) {
		const d = line[wend];
		if (q != 0) {
			if (d == q) {
				q = 0;
			};
		} else if (d == ('"': u8) || d == ('\'': u8)) {
			q = d;
		} else if (d == (' ': u8) || d == ('\t': u8) || d == (';': u8)
				|| d == ('|': u8) || d == ('&': u8) || d == ('>': u8)
				|| d == ('<': u8)) {
			break;
		};
		wend += 1;
	};
	const suffix = line[close + 1..wend];
	let wstart = *pn;
	for (wstart > 0) {
		const d = out[wstart - 1];
		if (d == (' ': u8) || d == ('\t': u8) || d == (';': u8)
				|| d == ('|': u8) || d == ('&': u8) || d == ('>': u8)
				|| d == ('<': u8)) {
			break;
		};
		wstart -= 1;
	};
	let pre: [256]u8 = [0...];
	let plen = 0z;
	for (let i = wstart; i < *pn && plen < len(pre); i += 1) {
		pre[plen] = out[i];
		plen += 1;
	};
	let n = wstart;
	for (let a = 0z; a < nalt; a += 1) {
		if (a > 0 && n < len(out)) {
			out[n] = (' ': u8);
			n += 1;
		};
		for (let i = 0z; i < plen && n < len(out); i += 1) {
			out[n] = pre[i];
			n += 1;
		};
		for (let i = 0z; i < len(alts[a]) && n < len(out); i += 1) {
			out[n] = alts[a][i];
			n += 1;
		};
		for (let i = 0z; i < len(suffix) && n < len(out); i += 1) {
			out[n] = suffix[i];
			n += 1;
		};
	};
	*pn = n;
	return wend;
};

// moves "< file" to a plain extra argument, since input here is a file
// argument. ~0z on misuse.
fn extract_input(line: []u8, out: []u8) size = {
	let quote = 0u8;
	let mark = NOBAR;
	for (let i = 0z; i < len(line); i += 1) {
		const c = line[i];
		if (quote != 0) {
			if (c == quote) {
				quote = 0;
			};
			continue;
		};
		if (c == ('"': u8) || c == ('\'': u8)) {
			quote = c;
			continue;
		};
		if (c == ('<': u8)) {
			mark = i;
			break;
		};
	};
	if (mark == NOBAR) {
		let n = 0z;
		for (let i = 0z; i < len(line) && n < len(out); i += 1) {
			out[n] = line[i];
			n += 1;
		};
		return n;
	};
	if (mark + 1 < len(line) && line[mark + 1] == ('<': u8)) {
		rt::println("here-doc not supported");
		return ~0z;
	};
	let s = mark + 1;
	for (s < len(line) && (line[s] == (' ': u8) || line[s] == ('\t': u8))) {
		s += 1;
	};
	let e = s;
	for (e < len(line) && line[e] != (' ': u8) && line[e] != ('\t': u8)
			&& line[e] != ('>': u8) && line[e] != ('|': u8)
			&& line[e] != (';': u8)) {
		e += 1;
	};
	if (e == s) {
		rt::println("usage: command < file");
		return ~0z;
	};
	const before = trim_slice(line[..mark]);
	const csp = lib::first_space(before);
	const ci = manual_find(before[..csp]);
	if (ci != NOFOUND && !MANUAL[ci].paths) {
		rt::println("< needs a command that takes a file");
		return ~0z;
	};
	let n = 0z;
	for (let i = 0z; i < mark && n < len(out); i += 1) {
		out[n] = line[i];
		n += 1;
	};
	if (n < len(out)) {
		out[n] = (' ': u8);
		n += 1;
	};
	for (let i = s; i < e && n < len(out); i += 1) {
		out[n] = line[i];
		n += 1;
	};
	for (let i = e; i < len(line) && n < len(out); i += 1) {
		out[n] = line[i];
		n += 1;
	};
	return n;
};

def MAXPIPE: size = 8;
const NOBAR: size = ~0z;

// Pipeline via temp files in /dev/pipe; stages run in order.
fn run_pipe(line: []u8, input: []u8, depth: size) bool = {
	const bar = find_bar(line);
	if (bar == NOBAR) {
		if (len(input) == 0) {
			return run_one(line);
		};
		let buf: [512]u8 = [0...];
		const n = put_input(buf[..], line, input);
		return run_one(buf[..n]);
	};
	if (depth >= MAXPIPE) {
		rt::println("too many pipes");
		return true;
	};
	const left = line[..bar];
	let right = line[bar + 1..];
	for (len(right) > 0 && (right[0] == (' ': u8) || right[0] == ('\t': u8))) {
		right = right[1..];
	};
	let name: [24]u8 = [0...];
	const pn = pipe_name(name[..], depth);
	if (!rt::redirect(*(&name[..pn]: *str), false)) {
		rt::println("cannot make the pipe");
		return true;
	};
	const ok = run_pipe(left, input, depth);
	rt::redirect("", false);
	const more = run_pipe(right, name[..pn], depth + 1);
	_ = rt::remove(*(&name[..pn]: *str));
	return ok && more;
};

fn find_bar(line: []u8) size = {
	let quote = 0u8;
	for (let i = 0z; i < len(line); i += 1) {
		const c = line[i];
		if (quote != 0) {
			if (c == quote) {
				quote = 0;
			};
			continue;
		};
		if (c == ('"': u8) || c == ('\'': u8)) {
			quote = c;
			continue;
		};
		if (c == ('|': u8)) {
			return i;
		};
	};
	return NOBAR;
};

fn pipe_name(buf: []u8, depth: size) size = {
	const prefix = *(&"/dev/pipe": *[]u8);
	let n = 0z;
	for (let i = 0z; i < len(prefix) && n < len(buf); i += 1) {
		buf[n] = prefix[i];
		n += 1;
	};
	if (n < len(buf)) {
		const d: u8 = (depth % 10): u8;
		buf[n] = ('0': u8) + d;
		n += 1;
	};
	return n;
};

fn put_input(buf: []u8, line: []u8, input: []u8) size = {
	let r = redirect { mark = 0, add = false };
	let cut = len(line);
	if (find_redirect(line, &r) && r.mark != 0) {
		cut = r.mark;
	};
	let n = 0z;
	for (let i = 0z; i < cut && n < len(buf); i += 1) {
		buf[n] = line[i];
		n += 1;
	};
	if (n < len(buf)) {
		buf[n] = (' ': u8);
		n += 1;
	};
	for (let i = 0z; i < len(input) && n < len(buf); i += 1) {
		buf[n] = input[i];
		n += 1;
	};
	if (cut < len(line) && n < len(buf)) {
		buf[n] = (' ': u8);
		n += 1;
	};
	for (let i = cut; i < len(line) && n < len(buf); i += 1) {
		buf[n] = line[i];
		n += 1;
	};
	return n;
};

fn run_one(line: []u8) bool = {
	const n = extract_input(line, inbuf[..]);
	if (n == ~0z) {
		last_status = 1;
		return true;
	};
	const work = inbuf[..n];
	let r = redirect { mark = 0, add = false };
	if (!find_redirect(work, &r) || r.mark == 0) {
		return run_command(work);
	};
	const skip: size = if (r.add) 2 else 1;
	let name = work[r.mark + skip..];
	let start = 0z;
	for (let i = 0z; i < len(name); i += 1) {
		if (name[i] != (' ': u8) && name[i] != ('\t': u8)) {
			start = i;
			break;
		};
	};
	let end = 0z;
	for (let i = 0z; i < len(name); i += 1) {
		if (name[i] != (' ': u8) && name[i] != ('\t': u8)) {
			end = i + 1;
		};
	};
	name = name[start..end];
	if (len(name) == 0) {
		rt::println("usage: command > file");
		return true;
	};
	const path = strip_quotes(*(&name: *str));
	if (!rt::redirect(path, r.add)) {
		rt::print("cannot write to ");
		rt::println(path);
		last_status = 1;
		return true;
	};
	const ok = run_command(work[..r.mark]);
	// The output goes back to the screen.
	rt::redirect("", false);
	return ok;
};

// like run_one but does not wait. registers a job.
fn run_background(line: []u8) void = {
	reap_jobs(false);
	let slot = 8z;
	for (let i = 0z; i < len(jobs); i += 1) {
		if (!jobs[i].active && slot == 8z) {
			slot = i;
		};
	};
	if (slot == 8z) {
		rt::println("too many background jobs");
		last_status = 1;
		return;
	};
	const n = extract_input(line, bgbuf[..]);
	if (n == ~0z) {
		last_status = 1;
		return;
	};
	let r = redirect { mark = 0, add = false };
	let cmdend = n;
	let have_redir = false;
	if (find_redirect(bgbuf[..n], &r) && r.mark != 0) {
		const skip: size = if (r.add) 2 else 1;
		let name = bgbuf[r.mark + skip..n];
		let start = 0z;
		for (let i = 0z; i < len(name); i += 1) {
			if (name[i] != (' ': u8) && name[i] != ('\t': u8)) {
				start = i;
				break;
			};
		};
		let end = 0z;
		for (let i = 0z; i < len(name); i += 1) {
			if (name[i] != (' ': u8) && name[i] != ('\t': u8)) {
				end = i + 1;
			};
		};
		name = name[start..end];
		if (len(name) > 0) {
			const path = strip_quotes(*(&name: *str));
			if (!rt::redirect(path, r.add)) {
				rt::print("cannot write to ");
				rt::println(path);
				last_status = 1;
				return;
			};
			have_redir = true;
			cmdend = r.mark;
		};
	};
	const wp = wm_prog(bgbuf[..cmdend]);
	const pid = if (len(*(&wp: *[]u8)) > 0) rt::spawn_shared(wp) else rt::spawn_shared(*(&bgbuf[..cmdend]: *str));
	_ = rt::setfg(~0u64);
	if (have_redir) {
		rt::redirect("", false);
	};
	if (pid == ~0u64) {
		rt::println("cannot run");
		last_status = 127;
		return;
	};
	jobs[slot].pid = pid;
	jobs[slot].active = true;
	const shown = trim_slice(bgbuf[..cmdend]);
	let cn = 0z;
	for (let i = 0z; i < len(shown) && cn < len(jobs[slot].cmd); i += 1) {
		jobs[slot].cmd[cn] = shown[i];
		cn += 1;
	};
	jobs[slot].cmdlen = cn;
	rt::print("[");
	rt::printnum((slot + 1): u64);
	rt::print("] ");
	rt::printnum(pid);
	rt::println("");
	last_status = 0;
};

fn reap_jobs(notify: bool) void = {
	for (let i = 0z; i < len(jobs); i += 1) {
		if (!jobs[i].active || rt::alive(jobs[i].pid)) {
			continue;
		};
		const st = rt::status(jobs[i].pid);
		if (notify) {
			rt::print("[");
			rt::printnum((i + 1): u64);
			rt::print("] done ");
			rt::write(jobs[i].cmd[..jobs[i].cmdlen]);
			rt::print(" status ");
			rt::printnum(if (st == ~0u64) 0 else st);
			rt::println("");
		};
		jobs[i].active = false;
	};
};

fn run_jobs() void = {
	reap_jobs(false);
	let any = false;
	for (let i = 0z; i < len(jobs); i += 1) {
		if (!jobs[i].active) {
			continue;
		};
		any = true;
		rt::print("[");
		rt::printnum((i + 1): u64);
		rt::print("] ");
		rt::printnum(jobs[i].pid);
		rt::print(" ");
		rt::println(*(&jobs[i].cmd[..jobs[i].cmdlen]: *str));
	};
	if (!any) {
		rt::println("no background jobs");
	};
};

fn parse_slot(rest: []u8) size = {
	let v: u64 = 0;
	if (len(rest) == 0) {
		return 0;
	};
	if (lib::number(trim_slice(rest), &v) == 0 || v < 1 || v > 8) {
		return 8z;
	};
	return (v - 1): size;
};

fn run_fg(rest: []u8) void = {
	reap_jobs(false);
	let slot = parse_slot(rest);
	if (slot == 8z) {
		// no number: the first active job
		for (let i = 0z; i < len(jobs); i += 1) {
			if (jobs[i].active && slot == 8z) {
				slot = i;
			};
		};
	};
	if (slot == 8z || !jobs[slot].active) {
		rt::println("fg: no such job");
		last_status = 1;
		return;
	};
	const pid = jobs[slot].pid;
	jobs[slot].active = false;
	_ = rt::setfg(pid);
	_ = wait_pid(pid);
};

fn run_wait_cmd(rest: []u8) void = {
	const t = trim_slice(rest);
	if (len(t) > 0) {
		let v: u64 = 0;
		if (lib::number(t, &v) != 0 && v >= 1 && v <= 8
				&& jobs[(v - 1): size].active) {
			const pid = jobs[(v - 1): size].pid;
			jobs[(v - 1): size].active = false;
			_ = wait_pid(pid);
			return;
		};
		if (lib::number(t, &v) != 0) {
			_ = wait_pid(v);
			return;
		};
		rt::println("usage: wait [job | pid]");
		last_status = 1;
		return;
	};
	for (true) {
		reap_jobs(false);
		let any = false;
		for (let i = 0z; i < len(jobs); i += 1) {
			if (jobs[i].active) {
				any = true;
			};
		};
		if (!any) {
			break;
		};
		rt::cop();
	};
	last_status = 0;
};

fn run_source_cmd(rest: []u8) void = {
	const t = trim_slice(rest);
	if (len(t) == 0) {
		rt::println("usage: source <file>");
		last_status = 1;
		return;
	};
	run_source_file(strip_quotes(*(&t: *str)));
};

fn run_source_file(path: str) void = {
	if (source_depth >= 4) {
		rt::println("source: nested too deep");
		last_status = 1;
		return;
	};
	const fd = posix::open(path, posix::O_RDONLY);
	if (fd < 0) {
		rt::print("source: cannot open ");
		rt::println(path);
		last_status = 1;
		return;
	};
	source_depth += 1;
	let plen = 0z;
	let skipping = false;
	let chunk: [64]u8 = [0...];
	for (true) {
		const k = posix::read(fd, chunk[..]);
		if (k == 0) {
			break;
		};
		for (let i = 0z; i < k; i += 1) {
			const c = chunk[i];
			if (c == ('\n': u8)) {
				if (!skipping && plen > 0) {
					_ = run_line(srcline[..plen]);
				};
				plen = 0;
				skipping = false;
			} else if (c != ('\r': u8)) {
				if (plen < len(srcline)) {
					srcline[plen] = c;
					plen += 1;
				} else {
					skipping = true;
				};
			};
			if (source_stop) {
				break;
			};
		};
		if (source_stop) {
			break;
		};
	};
	if (!source_stop && !skipping && plen > 0) {
		_ = run_line(srcline[..plen]);
	};
	_ = posix::close(fd);
	source_depth -= 1;
};

// exec cmd: run cmd, then leave the shell with its status
fn run_exec(rest: []u8) bool = {
	let cmdline = trim_slice(rest);
	for (len(cmdline) > 4 && str_eq(cmdline[..4], "exec")
			&& (cmdline[4] == (' ': u8) || cmdline[4] == ('\t': u8))) {
		cmdline = trim_slice(cmdline[4..]);
	};
	if (len(cmdline) == 0) {
		return true;
	};
	_ = run_pipe(cmdline, cmdline[0..0], 0);
	exec_exit = true;
	source_stop = true;
	return false;
};

// Runs a command. The line has its alias put in already.
fn run_command(line: []u8) bool = {
	const sp = lib::first_space(line);
	const cmd = line[..sp];
	const rest = if (sp < len(line)) line[sp + 1..] else line[0..0];
	if (len(cmd) == 0) {
		return true;
	};
	last_status = 0;
	if (str_eq(cmd, "exit")) {
		if (source_depth > 0) {
			source_stop = true;
			return true;
		};
		rt::println("bye");
		return false;
	} else if (str_eq(cmd, "exec")) {
		return run_exec(rest);
	} else if (str_eq(cmd, "help")) {
		run_help();
	} else if (str_eq(cmd, "tutorial")) {
		run_tutorial(rest);
	} else if (str_eq(cmd, "version")) {
		const vp: str = "/proc/version";
		run_cat(*(&vp: *[]u8));
	} else if (str_eq(cmd, "panic")) {
		rt::println("showing the panic screen; reboot after this");
		_ = rt::test_panic();
	} else if (str_eq(cmd, "fault")) {
		rt::println("forcing a kernel fault; reboot after this");
		_ = rt::test_fault();
	} else if (str_eq(cmd, "echo")) {
		run_echo(rest);
	} else if (str_eq(cmd, "cat")) {
		run_cat(expand_glob(rest));
	} else if (str_eq(cmd, "cd")) {
		run_cd(rest);
	} else if (str_eq(cmd, "pushd")) {
		run_pushd(rest);
	} else if (str_eq(cmd, "popd")) {
		run_popd();
	} else if (str_eq(cmd, "pwd")) {
		rt::println(rt::getcwd());
	} else if (str_eq(cmd, "type")) {
		run_type(rest);
	} else if (str_eq(cmd, "clear")) {
		out("\x1b[2J\x1b[H");
	} else if (str_eq(cmd, "env")) {
		run_env();
	} else if (str_eq(cmd, "export")) {
		run_export(rest);
	} else if (str_eq(cmd, "unset")) {
		run_unset(rest);
	} else if (str_eq(cmd, "alias")) {
		run_alias(rest);
	} else if (str_eq(cmd, "unalias")) {
		run_unalias(rest);
	} else if (str_eq(cmd, "history")) {
		run_history();
	} else if (str_eq(cmd, "which")) {
		run_which(rest);
	} else if (str_eq(cmd, "man")) {
		run_man(rest);
	} else if (str_eq(cmd, "uptime")) {
		rt::print("up ");
		rt::printnum(uptime_secs());
		rt::println(" seconds");
	} else if (str_eq(cmd, "date")) {
		run_date();
	} else if (str_eq(cmd, "free")) {
		let fb: [128]u8 = [0...];
		const k = rt::readfile("/proc/mem", fb[..]);
		rt::write(fb[..k]);
	} else if (str_eq(cmd, "vol")) {
		run_vol(rest);
	} else if (str_eq(cmd, "sleep")) {
		run_sleep(rest);
	} else if (str_eq(cmd, "true")) {
		// Nothing to do, and nothing went wrong.
		void;
	} else if (str_eq(cmd, "false")) {
		last_status = 1;
	} else if (str_eq(cmd, "source") || str_eq(cmd, ".")) {
		run_source_cmd(rest);
	} else if (str_eq(cmd, "jobs")) {
		run_jobs();
	} else if (str_eq(cmd, "fg")) {
		run_fg(rest);
	} else if (str_eq(cmd, "bg")) {
		run_background(rest);
	} else if (str_eq(cmd, "wait")) {
		run_wait_cmd(rest);
	} else if (str_eq(cmd, "write")) {
		run_write(rest);
	} else if (str_eq(cmd, "hd")) {
		run_hd(rest);
	} else if (str_eq(cmd, "weave")) {
		run_weave(rest);
	} else if (str_eq(cmd, "unweave")) {
		run_unweave(rest);
	} else if (str_eq(cmd, "post")) {
		run_post(rest);
	} else if (str_eq(cmd, "withdraw")) {
		run_withdraw(rest);
	} else if (str_eq(cmd, "cc")) {
		run_cc(rest);
	} else if (str_eq(cmd, "mkdir")) {
		run_mkdir(rest);
	} else if (str_eq(cmd, "touch")) {
		report(rt::create(*(&rest: *str)), "created", "cannot create");
	} else if (str_eq(cmd, "rm")) {
		run_rm(rest);
	} else if (len(*(&wm_prog(line): *[]u8)) > 0) {
		_ = run(glob_for(cmd, line));
	} else if (is_extprog(cmd)) {
		// external program with an image of its own
		_ = run(glob_for(cmd, line));
	} else if (is_path(cmd)) {
		// a path into the filesystem: the loader decides whether it
		// is an executable to run or a file to read
		_ = run(glob_for(cmd, line));
	} else if (str_eq(cmd, "user")) {
		const pid = rt::spawn(*(&rest: *str));
		if (pid == ~0u64) {
			rt::println("cannot spawn");
			last_status = 127;
		} else {
			_ = wait_pid(pid);
			rt::println("user process exited");
		};
	} else if (str_eq(cmd, "multi")) {
		run_multi();
	} else if (str_eq(cmd, "sync")) {
		if (rt::sync()) {
			rt::println("disk flushed");
		} else {
			rt::println("sync failed");
		};
	} else if (str_eq(cmd, "halt") || str_eq(cmd, "poweroff") || str_eq(cmd, "shutdown")) {
		rt::print("halting. ");
		rt::haltsys();
	} else if (str_eq(cmd, "reboot")) {
		rt::print("rebooting. ");
		rt::reboot();
	} else if (len(app_path(cmd)) > 0) {
		_ = run(glob_for(cmd, line));
	} else {
		rt::print("unknown command: ");
		rt::println(*(&cmd: *str));
		last_status = 127;
	};
	if (exec_exit) {
		return false;
	};
	return true;
};

fn starts(s: str, p: str) bool = {
	const b = *(&s: *[]u8);
	const pb = *(&p: *[]u8);
	if (len(b) < len(pb)) {
		return false;
	};
	for (let i = 0z; i < len(pb); i += 1) {
		if (b[i] != pb[i]) {
			return false;
		};
	};
	return true;
};

// waits for pid, SIGINT on ctrl-c, SIGKILL if that is ignored for 2s
fn wait_pid(pid: u64) u64 = {
	_ = rt::peekchr();
	let sent_at = 0u64;
	let sent = false;
	for (rt::alive(pid)) {
		if (rt::peekchr() == 3) {
			if (!sent) {
				_ = rt::sigsend(pid, 2);
				sent = true;
				sent_at = rt::millis();
				rt::println("^C");
			} else if (rt::millis() - sent_at > 2000) {
				_ = rt::kill(pid);
			};
		};
		rt::cop();
	};
	const st = rt::status(pid);
	const code = if (st == ~0u64) 0u64 else st;
	last_status = code;
	return code;
};

// wm, wm kit and wm:kit start the floating desktop; bao names pick Bao.
fn wm_prog(line: []u8) str = {
	let at = 0z;
	const w0 = shell_word(line, &at);
	if (str_eq(w0, "wm:bao") || str_eq(w0, "bao")) {
		return "/bin/bao";
	};
	if (str_eq(w0, "wm:kit")) {
		return "/bin/wm";
	};
	if (str_eq(w0, "wm")) {
		const w1 = shell_word(line, &at);
		if (str_eq(w1, "bao")) {
			return "/bin/bao";
		};
		if (str_eq(w1, "kit")) {
			return "/bin/wm";
		};
	};
	return "";
};

fn run(line: []u8) u64 = {
	const wp = wm_prog(line);
	if (len(*(&wp: *[]u8)) > 0) {
		let at = 0z;
		const w0 = shell_word(line, &at);
		if (!str_eq(w0, "bao")) {
			if (str_eq(*(&wp: *[]u8), "/bin/bao")) {
				rt::println("wm: starting bao");
			} else {
				rt::println("wm: starting");
			};
		};
	};
	const pid = if (len(*(&wp: *[]u8)) > 0) rt::spawn_shared(wp) else rt::spawn_shared(*(&line: *str));
	if (pid == ~0u64) {
		rt::println("cannot run");
		last_status = 127;
		return 127;
	};
	return wait_pid(pid);
};

fn report(ok: bool, yes: str, no: str) void = {
	if (ok) {
		rt::println(yes);
	} else {
		rt::println(no);
	};
};

fn is_path(cmd: []u8) bool = {
	if (len(cmd) == 0 || cmd[0] != ('/': u8)) {
		return false;
	};
	return rt::exists(*(&cmd: *str));
};

fn str_eq(b: []u8, s: str) bool = {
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

// Whether two sets of bytes are the same.
fn eqb(a: []u8, b: []u8) bool = {
	if (len(a) != len(b)) {
		return false;
	};
	for (let i = 0z; i < len(a); i += 1) {
		if (a[i] != b[i]) {
			return false;
		};
	};
	return true;
};

// Whether a name held in a fixed array is the same as a string. The array is
// longer than the name, with zeros after it, so only the name is compared.
fn eqname(held: []u8, name: []u8) bool = {
	const n = namelen(held);
	if (n != len(name)) {
		return false;
	};
	for (let i = 0z; i < n; i += 1) {
		if (held[i] != name[i]) {
			return false;
		};
	};
	return true;
};

// Writes a string to the console.
fn out(s: str) void = {
	rt::write(*(&s: *[]u8));
};

// Prints one file, or several one after another.
fn run_cat(rest: []u8) void = {
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(rest, &words);
	if (n == 0) {
		rt::println("usage: cat <path>...");
		return;
	};
	for (let i = 0z; i < n; i += 1) {
		const path = words[i];
		let buf: [512]u8 = [0...];
		const k = rt::readfile(*(&path: *str), buf[..]);
		if (k == 0) {
			rt::print("cat: cannot read ");
			rt::println(*(&path: *str));
			continue;
		};
		rt::write(buf[..k]);
		if (buf[k - 1] != ('\n': u8)) {
			rt::println("");
		};
	};
};

// Moves to another directory. With no name it goes back to the top.
fn run_cd(rest: []u8) void = {
	// With no name it goes back to the top, and with a dash it goes back
	// to where it was before.
	if (len(rest) == 0) {
		do_cd("/");
		return;
	};
	if (len(rest) == 1 && rest[0] == ('-': u8)) {
		if (prevlen == 0) {
			rt::println("cd: no previous directory");
			return;
		};
		do_cd(*(&prevdir[..prevlen]: *str));
		return;
	};
	do_cd(*(&rest: *str));
};

// Moves to a directory, remembering where it was.
fn do_cd(path: str) void = {
	const here = rt::getcwd();
	const hb = *(&here: *[]u8);
	prevlen = 0;
	for (let i = 0z; i < len(hb) && i < len(prevdir); i += 1) {
		prevdir[i] = hb[i];
		prevlen = i + 1;
	};
	if (!rt::chdir(path)) {
		rt::print("cd: no such directory: ");
		rt::println(path);
	};
};

// Puts the directory it is in on a stack and moves somewhere else.
fn run_pushd(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: pushd <path>");
		return;
	};
	if (ndirs >= MAXDIRS) {
		rt::println("pushd: the stack is full");
		return;
	};
	const here = rt::getcwd();
	const hb = *(&here: *[]u8);
	let n = 0z;
	for (let i = 0z; i < len(hb) && n + 1 < len(dirstack[ndirs]); i += 1) {
		dirstack[ndirs][n] = hb[i];
		n += 1;
	};
	dirlens[ndirs] = n;
	ndirs += 1;
	do_cd(*(&rest: *str));
	rt::println(*(&dirstack[ndirs - 1][..dirlens[ndirs - 1]]: *str));
};

// Takes the last directory off the stack and goes back to it.
fn run_popd() void = {
	if (ndirs == 0) {
		rt::println("popd: the stack is empty");
		return;
	};
	ndirs -= 1;
	const p = *(&dirstack[ndirs][..dirlens[ndirs]]: *str);
	do_cd(p);
	rt::println(p);
};

// What a command is: a command of the shell, a program, or a file.
fn run_type(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: type <command>");
		return;
	};
	const sp = lib::first_space(rest);
	const cmd = rest[..sp];
	const i = manual_find(cmd);
	if (i != NOFOUND && MANUAL[i].builtin) {
		rt::write(cmd);
		rt::println(": a command of the shell");
		return;
	};
	if (is_extprog(cmd)) {
		rt::write(cmd);
		rt::println(": a program, in /bin");
		return;
	};
	const app = app_path(cmd);
	if (len(app) > 0) {
		rt::write(cmd);
		rt::println(": an installed program, in /mnt/apps");
		return;
	};
	if (rt::exists(*(&cmd: *str))) {
		rt::write(cmd);
		rt::println(": a file");
		return;
	};
	rt::print("type: not found: ");
	rt::println(*(&cmd: *str));
};

// The environment, one variable to a line.
fn run_env() void = {
	for (let i = 0z; i < env_count; i += 1) {
		rt::print(namestr(env_names[i][..]));
		rt::print("=");
		rt::println(namestr(env_vals[i][..]));
	};
};

// Sets an environment variable.
fn run_export(rest: []u8) void = {
	if (len(rest) == 0) {
		run_env();
		return;
	};
	const eq = find_char(rest, ('=': u8));
	if (eq == NOFOUND) {
		rt::println("usage: export NAME=VALUE");
		return;
	};
	env_set(rest[..eq], rest[eq + 1..]);
};

// Removes an environment variable.
fn run_unset(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: unset NAME");
		return;
	};
	for (let i = 0z; i < env_count; i += 1) {
		if (!eqname(env_names[i][..], rest)) {
			continue;
		};
		// The ones after it move down, so the list stays packed.
		for (let j = i + 1; j < env_count; j += 1) {
			copy_str(env_names[j - 1][..], env_names[j][..]);
			copy_str(env_vals[j - 1][..], env_vals[j][..]);
		};
		env_count -= 1;
		return;
	};
	rt::print("unset: not set: ");
	rt::println(*(&rest: *str));
};

// Names a command for something else.
fn run_alias(rest: []u8) void = {
	if (len(rest) == 0) {
		for (let i = 0z; i < alias_count; i += 1) {
			rt::print(namestr(alias_names[i][..]));
			rt::print("=");
			rt::println(namestr(alias_vals[i][..]));
		};
		return;
	};
	const eq = find_char(rest, ('=': u8));
	if (eq == NOFOUND) {
		// A name on its own says what it stands for.
		const i = alias_find(rest);
		if (i == NOFOUND) {
			rt::print("alias: not an alias: ");
			rt::println(*(&rest: *str));
			return;
		};
		rt::print(namestr(alias_names[i][..]));
		rt::print("=");
		rt::println(namestr(alias_vals[i][..]));
		return;
	};
	alias_set(rest[..eq], rest[eq + 1..]);
};

// Forgets an alias.
fn run_unalias(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: unalias NAME");
		return;
	};
	const i = alias_find(rest);
	if (i == NOFOUND) {
		rt::print("unalias: not an alias: ");
		rt::println(*(&rest: *str));
		return;
	};
	for (let j = i + 1; j < alias_count; j += 1) {
		copy_str(alias_names[j - 1][..], alias_names[j][..]);
		copy_str(alias_vals[j - 1][..], alias_vals[j][..]);
	};
	alias_count -= 1;
};

// The commands that have been run, oldest first.
fn run_history() void = {
	for (let i = 0z; i < hist_count; i += 1) {
		rt::printnum((i + 1): u64);
		rt::print("  ");
		rt::println(namestr(hist[i][..hist_len[i]]));
	};
};

// Where a command is: a command of the shell's own, a program, or a path.
fn run_which(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: which <command>");
		return;
	};
	const sp = lib::first_space(rest);
	const cmd = rest[..sp];
	const i = manual_find(cmd);
	if (i != NOFOUND && MANUAL[i].builtin) {
		rt::write(cmd);
		rt::println(": a command of the shell");
		return;
	};
	if (is_extprog(cmd)) {
		rt::write(cmd);
		rt::print(": /bin/");
		rt::write(cmd);
		rt::println("");
		return;
	};
	const app = app_path(cmd);
	if (len(app) > 0) {
		rt::write(cmd);
		rt::print(": ");
		rt::println(app);
		return;
	};
	if (rt::exists(*(&cmd: *str))) {
		rt::write(cmd);
		rt::println("");
		return;
	};
	rt::print("which: not found: ");
	rt::println(*(&cmd: *str));
};

// What a command does.
fn run_man(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: man <command>");
		return;
	};
	const sp = lib::first_space(rest);
	const cmd = rest[..sp];
	const i = manual_find(cmd);
	if (i == NOFOUND) {
		rt::print("man: nothing known about ");
		rt::println(*(&cmd: *str));
		return;
	};
	rt::print(MANUAL[i].name);
	rt::print(" - ");
	rt::println(MANUAL[i].help);
};

// One command, with the line that says what it does. The name is padded so
// the words all start in the same place.
fn help_line(e: entry) void = {
	rt::print("  ");
	rt::print(e.name);
	const n = len(*(&e.name: *[]u8));
	for (let i = n; i < 9; i += 1) {
		rt::print(" ");
	};
	rt::println(e.help);
};

// What can be done. Every command there is, and the one line that says what
// it does; the walk through the system is the tutorial.
fn run_help() void = {
	rt::println("bunix shell. The commands are:");
	for (let i = 0z; i < len(MANUAL); i += 1) {
		help_line(MANUAL[i]);
	};
	rt::println("");
	rt::println("The up and down arrows walk what has been run, the left and");
	rt::println("right ones move along the line.");
	rt::println("A > at the end of a line sends the output to a file, a >>");
	rt::println("adds to what is already in it, a < reads from a file, and");
	rt::println("a | hands it to the next command, as in cat /tmp/x | wc -l.");
	rt::println("Commands join with ; && and ||, $NAME and $? expand, a tab");
	rt::println("completes names, and a trailing & runs in the background");
	rt::println("(jobs, fg, wait). source runs a file of commands; the file");
	rt::println("/usr/etc/rc runs at startup. Ctrl-C interrupts a program.");
	rt::println("Type tutorial for a walk through the system.");
};

// How many chapters the tutorial has, besides the opening page.
def CHAPTERS: size = 5;

fn run_tutorial(rest: []u8) void = {
	let a = rest;
	for (len(a) > 0 && (a[0] == (' ': u8) || a[0] == ('\t': u8))) {
		a = a[1..];
	};
	let end = len(a);
	for (end > 0 && (a[end - 1] == (' ': u8) || a[end - 1] == ('\t': u8))) {
		end -= 1;
	};
	a = a[..end];
	if (len(a) == 0) {
		tut_page(0);
		return;
	};
	if (str_eq(a, "all")) {
		for (let p = 0z; p <= CHAPTERS; p += 1) {
			if (p > 0) {
				rt::println("");
			};
			tut_page(p);
		};
		return;
	};
	let n: u64 = 0;
	if (lib::number(a, &n) == 0 || n > (CHAPTERS: u64)) {
		rt::println("usage: tutorial [1-5|all]");
		return;
	};
	tut_page(n: size);
};

fn tut_page(p: size) void = {
	if (p == 0) {
		tut_intro();
	} else if (p == 1) {
		tut_where();
	} else if (p == 2) {
		tut_files();
	} else if (p == 3) {
		tut_find();
	} else if (p == 4) {
		tut_devices();
	} else {
		tut_machine();
	};
};

fn tut_intro() void = {
	rt::println("Bunix tutorial");
	rt::println("");
	rt::println("Bunix is a small Unix. It starts one program, the shell, and the");
	rt::println("shell is where you work. The one idea to keep is that everything");
	rt::println("you can name is a file: a directory, the disk, the kernel, the");
	rt::println("memory, even a pipe.");
	rt::println("");
	rt::println("Read a chapter with");
	rt::println("  tutorial 1    where you are");
	rt::println("  tutorial 2    files and directories");
	rt::println("  tutorial 3    finding things");
	rt::println("  tutorial 4    files that are not files");
	rt::println("  tutorial 5    programs and the machine");
	rt::println("  tutorial all  all five");
	rt::println("");
	rt::println("man <command> says what one command does.");
};

fn tut_where() void = {
	rt::println("1  where you are");
	rt::println("");
	rt::println("Every process has a working directory, and pwd says what it is.");
	rt::println("");
	rt::println("  ush> pwd");
	rt::println("  /");
	rt::println("");
	rt::println("cd moves it. A path that does not start with / is looked for from");
	rt::println("there. pushd remembers a directory and popd comes back to it.");
	rt::println("");
	rt::println("  ush> cd /tmp");
	rt::println("  ush> pwd");
	rt::println("  /tmp");
	rt::println("");
	rt::println("ls lists a directory. ls -l adds the size, or says it is a");
	rt::println("directory, and ls -R walks the whole tree.");
	rt::println("");
	rt::println("  ush> ls /dev");
	rt::println("  ush> ls -l /bin");
};

fn tut_files() void = {
	rt::println("2  files and directories");
	rt::println("");
	rt::println("write puts text in a file. It does not add a line end, so say \\n");
	rt::println("where you want one.");
	rt::println("");
	rt::println("  ush> write /tmp/note.txt \"one\\ntwo\\n\"");
	rt::println("  ush> cat /tmp/note.txt");
	rt::println("");
	rt::println("cat prints a file, mkdir makes a directory and touch an empty");
	rt::println("one. cp copies a file, cp -r a whole tree, and mv moves.");
	rt::println("");
	rt::println("  ush> mkdir /tmp/work");
	rt::println("  ush> cp /tmp/note.txt /tmp/work/copy.txt");
	rt::println("  ush> rm -r /tmp/work");
	rt::println("");
	rt::println("A name with a space in it goes in quotes.");
	rt::println("");
	rt::println("  ush> write \"/tmp/two words.txt\" \"hi\\n\"");
	rt::println("  ush> cat \"/tmp/two words.txt\"");
	rt::println("");
	rt::println("Words can grow before the command runs. $NAME is a variable, $? ");
	rt::println("the last exit status, $((...)) arithmetic, $(...) the output of");
	rt::println("a command, and {a,b} or {1..9} pick a few words at once.");
	rt::println("");
	rt::println("  ush> echo $((2 + 3)) $(echo hi) x{1..3}y");
	rt::println("  5 hi x1y x2y x3y");
};

fn tut_find() void = {
	rt::println("3  finding things");
	rt::println("");
	rt::println("The small programs take a file and say something about it.");
	rt::println("");
	rt::println("  ush> wc -l /tmp/note.txt       how many lines");
	rt::println("  ush> head -2 /tmp/note.txt     the first two");
	rt::println("  ush> tail -2 /tmp/note.txt     the last two");
	rt::println("  ush> sort /tmp/note.txt        the lines in order");
	rt::println("  ush> grep one /tmp/note.txt    the lines holding one");
	rt::println("");
	rt::println("cut takes part of each line, and tr changes characters.");
	rt::println("");
	rt::println("  ush> cut -d \" \" -f 1 /tmp/note.txt");
	rt::println("  ush> tr a-z A-Z /tmp/note.txt");
	rt::println("");
	rt::println("A * in a name stands for any run of characters, and the shell");
	rt::println("looks for it before the program runs, so a command that takes");
	rt::println("paths can be given a pattern.");
	rt::println("");
	rt::println("  ush> ls /usr/include/std*.h");
	rt::println("  ush> find /usr/src -name \"*.c\"");
};

fn tut_devices() void = {
	rt::println("4  files that are not files");
	rt::println("");
	rt::println("Some files are made when you read them.");
	rt::println("");
	rt::println("  ush> cat /proc/mem      the memory");
	rt::println("  ush> cat /proc/uptime   seconds since it started");
	rt::println("  ush> hd /dev/bootsec    the boot sector, in hex");
	rt::println("");
	rt::println("The output of a command can go to a file instead of the screen,");
	rt::println("with > to start the file over and >> to add to it.");
	rt::println("");
	rt::println("  ush> ls /usr/include > /tmp/list");
	rt::println("  ush> wc -l /tmp/list");
	rt::println("");
	rt::println("A | is a pipe, and a pipe is a file: the command on the left");
	rt::println("writes it, and the command on the right is given it.");
	rt::println("");
	rt::println("  ush> cat /tmp/list | sort");
	rt::println("  ush> cat /tmp/list | grep std | wc -l");
};

fn tut_machine() void = {
	rt::println("5  programs and the machine");
	rt::println("");
	rt::println("A program with an image of its own is in /bin and is run by its");
	rt::println("name. The shell hands it the rest of the line, not its own name.");
	rt::println("");
	rt::println("  ush> sort -r /tmp/list");
	rt::println("");
	rt::println("The C compiler is part of the system.");
	rt::println("");
	rt::println("  ush> write /tmp/hi.c \"int puts();\\n\"");
	rt::println("  ush> write -a /tmp/hi.c \"int main(void){puts(\\\"hi\\\");}\\n\"");
	rt::println("  ush> cc -o /tmp/hi /tmp/hi.c");
	rt::println("  ush> /tmp/hi");
	rt::println("");
	rt::println("Some commands are about the machine: free for the memory, df for");
	rt::println("the disk, ps for the programs that are running.");
	rt::println("");
	rt::println("install puts Bunix on a disk and asks before it writes. halt");
	rt::println("stops it. reboot restarts it.");
	rt::println("");
	rt::println("A disk you start Bunix from is mounted at /mnt. The rest is in");
	rt::println("memory, so a file you put in /mnt is the one that is still there");
	rt::println("the next time the machine starts.");
};

// Waits for a number of seconds.
// The machine's volume, through /dev/audioctl. With no argument it says
// what the volume is; with a number it sets it. The setting belongs to the
// machine, not to one program, so it survives a change of tune.
fn run_vol(rest: []u8) void = {
	let n = len(rest);
	for (n > 0 && (rest[n - 1] == (' ': u8) || rest[n - 1] == ('\t': u8)
			|| rest[n - 1] == ('\n': u8) || rest[n - 1] == ('\r': u8))) {
		n -= 1;
	};
	const arg = rest[..n];
	if (len(arg) > 0) {
		let v = 0u64;
		if (lib::number(arg, &v) == 0 || v > 100) {
			rt::println("usage: vol <0-100>");
			return;
		};
		let buf: [16]u8 = [0...];
		const head = *(&"volume ": *[]u8);
		let k = 0z;
		for (let i = 0z; i < len(head); i += 1) {
			buf[k] = head[i];
			k += 1;
		};
		let tmp: [20]u8 = [0...];
		let m = len(tmp);
		if (v == 0) {
			m -= 1;
			tmp[m] = ('0': u8);
		} else {
			let q = v;
			for (q > 0) {
				m -= 1;
				tmp[m] = ('0': u8) + (q % 10): u8;
				q /= 10;
			};
		};
		for (let i = m; i < len(tmp); i += 1) {
			buf[k] = tmp[i];
			k += 1;
		};
		if (rt::writefile("/dev/audioctl", buf[..k]) != k) {
			rt::println("vol: no sound card");
			return;
		};
	};
	let b: [64]u8 = [0...];
	const got = rt::readfile("/dev/audioctl", b[..]);
	let at = 0z;
	let cur = 0u64;
	for (let field = 0z; field < 4; field += 1) {
		for (at < got && (b[at] == (' ': u8) || b[at] == ('\n': u8)
				|| b[at] == ('\t': u8) || b[at] == ('\r': u8))) {
			at += 1;
		};
		const used = lib::number(b[at..got], &cur);
		if (used == 0) {
			rt::println("vol: no sound card");
			return;
		};
		at += used;
	};
	rt::print("volume ");
	rt::printnum(cur);
	rt::println("");
};

fn run_sleep(rest: []u8) void = {
	let secs: u64 = 0;
	if (lib::number(rest, &secs) == 0) {
		rt::println("usage: sleep <seconds>");
		return;
	};
	_ = rt::sleep_ms(secs * 1000);
};

// The seconds since the machine started.
fn run_echo(rest: []u8) void = {
	let end = len(rest);
	for (end > 0 && (rest[end - 1] == (' ': u8) || rest[end - 1] == ('\t': u8))) {
		end -= 1;
	};
	let said = rest[..end];
	let nl = true;
	if (len(said) >= 2 && said[0] == ('-': u8) && said[1] == ('n': u8)
			&& (len(said) == 2 || said[2] == (' ': u8) || said[2] == ('\t': u8))) {
		nl = false;
		said = said[2..];
		for (len(said) > 0 && (said[0] == (' ': u8) || said[0] == ('\t': u8))) {
			said = said[1..];
		};
	};
	if (len(said) >= 2 && ((said[0] == ('"': u8) && said[len(said) - 1] == ('"': u8))
			|| (said[0] == 39 && said[len(said) - 1] == 39))) {
		said = said[1..len(said) - 1];
	};
	rt::write(said);
	if (nl) {
		rt::println("");
	};
};

fn run_date() void = {
	let b: [64]u8 = [0...];
	const n = rt::readfile("/proc/date", b[..]);
	if (n == 0) {
		rt::println("date: no clock");
		return;
	};
	rt::write(b[..n]);
};

fn uptime_secs() u64 = {
	let buf: [64]u8 = [0...];
	const n = rt::readfile("/proc/uptime", buf[..]);
	let v: u64 = 0;
	for (let i = 0z; i < n; i += 1) {
		const c = buf[i];
		if (c < ('0': u8) || c > ('9': u8)) {
			break;
		};
		v = v * 10 + ((c - ('0': u8)): u64);
	};
	return v;
};

// Starts three programs at once.
fn run_multi() void = {
	let ids: [3]u64 = [0u64, 0u64, 0u64];
	for (let i = 0z; i < 3; i += 1) {
		let arg: [8]u8 = [0...];
		arg[0] = '/': u8;
		arg[1] = 's': u8;
		arg[2] = 'p': u8;
		arg[3] = 'i': u8;
		arg[4] = 'n': u8;
		arg[5] = ' ': u8;
		arg[6] = ('1': u8) + (i: u8);
		const s = *(&arg[..7]: *str);
		ids[i] = rt::spawn(s);
	};
	for (true) {
		let live = false;
		for (let i = 0z; i < 3; i += 1) {
			if (rt::alive(ids[i])) {
				live = true;
			};
		};
		if (!live) {
			break;
		};
		rt::cop();
	};
	rt::println("all user processes exited");
};

// Turns the escapes a person actually types at the shell into bytes. Without
// this, "write f "a\nb"" would store a backslash and an n.
fn unescape(src: []u8) []u8 = {
	let n = 0z;
	let i = 0z;
	for (i < len(src) && n < len(scratch); i += 1) {
		let c = src[i];
		if (c == ('\\': u8) && i + 1 < len(src)) {
			const e = src[i + 1];
			i += 1;
			if (e == ('n': u8)) {
				c = ('\n': u8);
			} else if (e == ('t': u8)) {
				c = ('\t': u8);
			} else if (e == ('r': u8)) {
				c = ('\r': u8);
			} else if (e == ('0': u8)) {
				c = 0;
			} else {
				c = e;
			};
		};
		scratch[n] = c;
		n += 1;
	};
	return scratch[..n];
};

// Writes a file, or adds to one that is already there.
fn run_write(rest: []u8) void = {
	let body = rest;
	let do_append = false;
	if (len(body) >= 3 && body[0] == ('-': u8) && body[1] == ('a': u8)
			&& (body[2] == (' ': u8) || body[2] == ('\t': u8))) {
		do_append = true;
		body = body[3..];
		for (len(body) > 0 && (body[0] == (' ': u8) || body[0] == ('\t': u8))) {
			body = body[1..];
		};
	};
	// The path is the first word of the line, and it can be in quotes so
	// that it can hold spaces in it.
	let path: []u8 = body[0..0];
	let raw: []u8 = body[0..0];
	if (len(body) > 0 && (body[0] == ('"': u8) || body[0] == 39)) {
		const q = body[0];
		let i = 1z;
		for (i < len(body) && body[i] != q) {
			i += 1;
		};
		path = body[1..i];
		// What is left is the text, without the space in front of it.
		let j = i + 1;
		for (j < len(body) && (body[j] == (' ': u8) || body[j] == ('\t': u8))) {
			j += 1;
		};
		raw = body[j..];
	} else {
		const w = lib::first_space(body);
		if (w == len(body)) {
			rt::println("usage: write [-a] <path> <text>");
			return;
		};
		path = body[..w];
		raw = body[w + 1..];
	};
	if (len(path) == 0) {
		rt::println("usage: write [-a] <path> <text>");
		return;
	};
	if (len(raw) >= 2) {
		const db = *(&raw: *[]u8);
		if ((db[0] == ('"': u8) && db[len(db) - 1] == ('"': u8))
				|| (db[0] == 39 && db[len(db) - 1] == 39)) {
			raw = raw[1..len(raw) - 1];
		};
	};
	const text = unescape(raw);
	let k = 0z;
	if (do_append) {
		k = rt::appendto(*(&path: *str), text);
	} else {
		k = rt::writefile(*(&path: *str), text);
	};
	rt::print("wrote ");
	rt::printnum(k: u64);
	rt::println(" bytes");
};

fn hexdig(v: u8) u8 = {
	if (v < 10) {
		return ('0': u8) + v;
	};
	return ('a': u8) + (v - 10);
};

// Decimal, for "hd <path> <offset>".
fn parse_num(s: []u8) size = {
	let n = 0z;
	for (let i = 0z; i < len(s); i += 1) {
		if (s[i] < ('0': u8) || s[i] > ('9': u8)) {
			break;
		};
		n = n * 10 + (s[i] - ('0': u8));
	};
	return n;
};

// A hex dump, "hd <path> [offset]".
fn run_hd(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: hd <path> [offset]");
		return;
	};
	const sp = lib::first_space(rest);
	const path = rest[..sp];
	let off = 0z;
	if (sp < len(rest)) {
		off = parse_num(rest[sp + 1..]);
	};
	const window = rt::page_alloc(16);
	if (window == 0) {
		rt::println("hd: out of memory");
		return;
	};
	const view = (window: *[65536]u8)[..];
	const n = rt::readfile(*(&path: *str), view);
	if (n == 0) {
		rt::println("no such file");
		return;
	};
	for (let i = off; i < n; i += 16) {
		rt::putc(hexdig((i >> 12): u8 & 0x0f));
		rt::putc(hexdig((i >> 8): u8 & 0x0f));
		rt::putc(hexdig((i >> 4): u8 & 0x0f));
		rt::putc(hexdig(i: u8 & 0x0f));
		rt::print(": ");
		for (let j = 0z; j < 16 && i + j < n; j += 1) {
			const b = view[i + j];
			rt::putc(hexdig(b >> 4));
			rt::putc(hexdig(b & 0x0f));
			rt::putc(' ');
		};
		rt::println("");
	};
};

// One word of a control command. Paths here never contain spaces in practice,
// and the kernel rejects anything it cannot resolve.
fn shell_word(s: []u8, at: *size) []u8 = {
	for (*at < len(s) && (s[*at] == (' ': u8) || s[*at] == ('\t': u8))) {
		*at += 1;
	};
	const start = *at;
	for (*at < len(s) && s[*at] != (' ': u8) && s[*at] != ('\t': u8)) {
		*at += 1;
	};
	return s[start..*at];
};

fn send_ctl(path: str, op: str, a: []u8, b: []u8) bool = {
	let buf: [256]u8 = [0...];
	let n = 0z;
	const head = *(&op: *[]u8);
	put_into(buf[..], &n, head);
	if (len(a) > 0) {
		buf[n] = ' ': u8;
		n += 1;
		put_into(buf[..], &n, a);
	};
	if (len(b) > 0) {
		buf[n] = ' ': u8;
		n += 1;
		put_into(buf[..], &n, b);
	};
	return rt::writefile(path, buf[..n]) != 0;
};

// Grafts and posted services are control files, not special system calls. The
// shell is just another program using the same files any other program can.
fn run_weave(rest: []u8) void = {
	let at = 0z;
	const src = shell_word(rest, &at);
	const dst = shell_word(rest, &at);
	if (len(src) == 0 || len(dst) == 0) {
		rt::println("usage: weave <source> <destination>");
		return;
	};
	if (!send_ctl("/dev/weave", "weave", src, dst)) {
		rt::println("weave: cannot graft that path");
	};
};

fn run_unweave(rest: []u8) void = {
	let at = 0z;
	const dst = shell_word(rest, &at);
	if (len(dst) == 0) {
		rt::println("usage: unweave <destination>");
		return;
	};
	if (!send_ctl("/dev/weave", "unweave", dst, [])) {
		rt::println("unweave: no graft at that path");
	};
};

fn run_post(rest: []u8) void = {
	let at = 0z;
	const name = shell_word(rest, &at);
	const path = shell_word(rest, &at);
	if (len(name) == 0 || len(path) == 0) {
		rt::println("usage: post <name> <directory>");
		return;
	};
	if (!send_ctl("/dev/dockctl", "post", name, path)) {
		rt::println("post: cannot publish that directory");
	};
};

fn run_withdraw(rest: []u8) void = {
	let at = 0z;
	const name = shell_word(rest, &at);
	if (len(name) == 0) {
		rt::println("usage: withdraw <name>");
		return;
	};
	if (!send_ctl("/dev/dockctl", "withdraw", name, [])) {
		rt::println("withdraw: no such posted service");
	};
};

// Append one piece onto the end of a buffer.
fn put_into(out: []u8, at: *size, s: []u8) void = {
	for (let i = 0z; i < len(s) && *at < len(out); i += 1) {
		out[*at] = s[i];
		*at = *at + 1;
	};
};

// cc is a program with an image of its own. The shell only hands it the words
// that came after the command name, just as it does for every other command.
fn run_cc(rest: []u8) void = {
	let line: [4096]u8 = [0...];
	let n = 0z;
	put_into(line[..], &n, *(&"/bin/cc ": *[]u8));
	put_into(line[..], &n, rest);
	const pid = rt::spawn_shared(*(&line[..n]: *str));
	if (pid == ~0u64) {
		rt::println("cannot run");
		return;
	};
	for (rt::alive(pid)) {
		rt::cop();
	};
};

// Makes a directory. With -p the directories above it are made as well.
fn run_mkdir(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: mkdir [-p] <path>");
		return;
	};
	let path = rest;
	let parents = false;
	if (len(path) >= 2 && path[0] == ('-': u8) && path[1] == ('p': u8)
			&& (len(path) == 2 || path[2] == (' ': u8) || path[2] == ('\t': u8))) {
		parents = true;
		path = path[2..];
		for (len(path) > 0 && (path[0] == (' ': u8) || path[0] == ('\t': u8))) {
			path = path[1..];
		};
	};
	if (len(path) == 0) {
		rt::println("usage: mkdir [-p] <path>");
		return;
	};
	if (parents) {
		if (mkdir_p(path)) {
			rt::println("created");
		} else {
			rt::println("cannot create");
		};
		return;
	};
	report(rt::mkdir(*(&path: *str)), "created", "cannot create");
};

// Removes a file, or with -r a whole tree of them.
fn run_rm(rest: []u8) void = {
	if (len(rest) == 0) {
		rt::println("usage: rm [-r] <path>");
		return;
	};
	let path = rest;
	let deep = false;
	if (len(path) >= 2 && path[0] == ('-': u8) && path[1] == ('r': u8)
			&& (len(path) == 2 || path[2] == (' ': u8) || path[2] == ('\t': u8))) {
		deep = true;
		path = path[2..];
		for (len(path) > 0 && (path[0] == (' ': u8) || path[0] == ('\t': u8))) {
			path = path[1..];
		};
	};
	if (len(path) == 0) {
		rt::println("usage: rm [-r] <path>");
		return;
	};
	if (deep) {
		report(remove_tree(path, 0), "removed", "cannot remove");
		return;
	};
	report(rt::remove(*(&path: *str)), "removed", "cannot remove");
};

// The environment, kept for the shell.
fn env_set(name: []u8, val: []u8) void = {
	for (let i = 0z; i < env_count; i += 1) {
		if (eqname(env_names[i][..], name)) {
			copy_str(env_vals[i][..], val);
			return;
		};
	};
	if (env_count >= MAXENV) {
		rt::println("export: no room for any more");
		return;
	};
	copy_str(env_names[env_count][..], name);
	copy_str(env_vals[env_count][..], val);
	env_count += 1;
};

// An alias, kept for the shell.
fn alias_set(name: []u8, val: []u8) void = {
	for (let i = 0z; i < alias_count; i += 1) {
		if (eqname(alias_names[i][..], name)) {
			copy_str(alias_vals[i][..], val);
			return;
		};
	};
	if (alias_count >= MAXALIAS) {
		rt::println("alias: no room for any more");
		return;
	};
	copy_str(alias_names[alias_count][..], name);
	copy_str(alias_vals[alias_count][..], val);
	alias_count += 1;
};

fn alias_find(name: []u8) size = {
	for (let i = 0z; i < alias_count; i += 1) {
		if (eqname(alias_names[i][..], name)) {
			return i;
		};
	};
	return NOFOUND;
};

fn manual_find(name: []u8) size = {
	for (let i = 0z; i < len(MANUAL); i += 1) {
		const b = *(&MANUAL[i].name: *[]u8);
		if (eqb(b, name)) {
			return i;
		};
	};
	return NOFOUND;
};

// Puts the text an alias stands for in place of the command. The rest of the
// line is left where it was.
fn expand_alias(line: []u8) []u8 = {
	const sp = lib::first_space(line);
	const cmd = line[..sp];
	const i = alias_find(cmd);
	if (i == NOFOUND) {
		return line;
	};
	let n = 0z;
	const v = unquote(alias_vals[i][..]);
	for (let k = 0z; k < len(v) && n < len(expbuf); k += 1) {
		expbuf[n] = v[k];
		n += 1;
	};
	if (sp < len(line)) {
		if (n > 0 && n < len(expbuf)) {
			expbuf[n] = (' ': u8);
			n += 1;
		};
		for (let k = sp + 1; k < len(line) && n < len(expbuf); k += 1) {
			expbuf[n] = line[k];
			n += 1;
		};
	};
	return expbuf[..n];
};

// A string with the quotes around it taken off, if it has any.
fn unquote(s: []u8) []u8 = {
	const n = namelen(s);
	if (n >= 2) {
		const q = s[0];
		if ((q == ('"': u8) || q == 39) && s[n - 1] == q) {
			return s[1..n - 1];
		};
	};
	return s[..n];
};

// Expands the names in a command line. A word with a * in it is replaced by
// the names that match it, and a word that matches nothing is left as it
// was, so the program can say that it cannot find it.
fn expand_glob(line: []u8) []u8 = {
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let out = 0z;
	let any = false;
	for (let i = 0z; i < n; i += 1) {
		const w = words[i];
		if (i > 0 && out < len(globbuf)) {
			globbuf[out] = (' ': u8);
			out += 1;
		};
		if (!lib::has_star(w)) {
			out += put_word(globbuf[out..], w);
			continue;
		};
		const cnt = glob_one(w);
		if (cnt == 0) {
			// Nothing matched, so the word stays as it was.
			out += put_word(globbuf[out..], w);
			continue;
		};
		for (let j = 0z; j < cnt && out < len(globbuf); j += 1) {
			globbuf[out] = namesbuf[j];
			out += 1;
		};
		any = true;
	};
	if (!any) {
		return line;
	};
	return globbuf[..out];
};

// A word put into a buffer, with quotes around it when it holds spaces, so
// that it is still one word when the line is split again.
fn put_word(buf: []u8, w: []u8) size = {
	let space = false;
	for (let j = 0z; j < len(w); j += 1) {
		if (w[j] == (' ': u8) || w[j] == ('\t': u8)) {
			space = true;
		};
	};
	let n = 0z;
	if (space && n < len(buf)) {
		buf[n] = ('"': u8);
		n += 1;
	};
	for (let j = 0z; j < len(w) && n < len(buf); j += 1) {
		buf[n] = w[j];
		n += 1;
	};
	if (space && n < len(buf)) {
		buf[n] = ('"': u8);
		n += 1;
	};
	return n;
};

// The names in a directory that match a pattern, written into namesbuf. The
// pattern is the last part of the word, and the directory is what comes
// before it. How many names there are is returned.
fn glob_one(word: []u8) size = {
	// The directory the names are in, the pattern itself, and the part of
	// the word that goes in front of a name.
	let dir: []u8 = *(&".": *[]u8);
	let pat = word;
	let prefix: []u8 = word[0..0];
	let slash = NOFOUND;
	for (let i = 0z; i < len(word); i += 1) {
		if (word[i] == ('/': u8)) {
			slash = i;
		};
	};
	if (slash != NOFOUND) {
		dir = if (slash == 0) *(&"/": *[]u8) else word[..slash];
		pat = word[slash + 1..];
		prefix = word[..slash + 1];
	};
	let buf: [1024]u8 = [0...];
	const n = rt::readdir(*(&dir: *str), buf[..]);
	if (n == 0) {
		return 0;
	};
	let cnt = 0z;
	let start = 0z;
	for (let i = 0z; i <= n; i += 1) {
		if (i == n || buf[i] == ('\n': u8)) {
			if (i > start) {
				const name = buf[start..i];
				if (!lib::matches(name, pat)) {
					start = i + 1;
					continue;
				};
				// The names are separated by a space, so the caller can
				// take them one after another.
				if (cnt > 0 && cnt < len(namesbuf)) {
					namesbuf[cnt] = (' ': u8);
					cnt += 1;
				};
				for (let j = 0z; j < len(prefix) && cnt < len(namesbuf); j += 1) {
					namesbuf[cnt] = prefix[j];
					cnt += 1;
				};
				for (let j = 0z; j < len(name) && cnt < len(namesbuf); j += 1) {
					namesbuf[cnt] = name[j];
					cnt += 1;
				};
			};
			start = i + 1;
		};
	};
	return cnt;
};

// Expands the names in a command line, but only for a command that takes
// paths. The text of a write is not a path, and a * in it is just a *.
fn glob_for(cmd: []u8, line: []u8) []u8 = {
	const i = manual_find(cmd);
	if (i == NOFOUND || !MANUAL[i].paths) {
		return line;
	};
	return expand_glob(line);
};

// Remembers a command, so the arrow keys can bring it back.
fn hist_add(line: []u8) void = {
	if (len(line) == 0) {
		return;
	};
	// The same command twice running is not worth keeping.
	if (hist_count > 0) {
		const last = hist_count - 1;
		if (hist_len[last] == len(line) && eqb(hist[last][..hist_len[last]], line)) {
			return;
		};
	};
	if (hist_count == MAXHIST) {
		// The oldest one goes, to make room for the newest.
		for (let i = 0z; i + 1 < MAXHIST; i += 1) {
			for (let j = 0z; j < len(hist[i + 1]); j += 1) {
				hist[i][j] = hist[i + 1][j];
			};
			hist_len[i] = hist_len[i + 1];
		};
		hist_count -= 1;
	};
	let n = len(line);
	if (n > HISTLEN) {
		n = HISTLEN;
	};
	for (let i = 0z; i < n; i += 1) {
		hist[hist_count][i] = line[i];
	};
	hist_len[hist_count] = n;
	hist_count += 1;
};

// A command from the history, put into the line.
fn hist_copy(buf: []u8, i: size) size = {
	if (i >= hist_count) {
		return 0;
	};
	let n = hist_len[i];
	if (n > len(buf)) {
		n = len(buf);
	};
	for (let k = 0z; k < n; k += 1) {
		buf[k] = hist[i][k];
	};
	return n;
};

// Reads a line. The arrow keys walk the history and move along the line.
fn read_line(buf: []u8) size = {
	let n = 0z;
	let lpos = 0z;
	hist_pos = hist_count;
	for (true) {
		const c = rt::readchr();
		if (c == 0) {
			rt::cop();
			continue;
		};
		if (c == 0x1B) {
			// An escape sequence: the arrow keys and the like.
			const c1 = wait_byte();
			if (c1 != ('[': u8)) {
				continue;
			};
			const c2 = wait_byte();
			if (c2 == ('A': u8)) {
				// Up: the command before this one.
				if (hist_count > 0 && hist_pos > 0) {
					const old = lpos;
					hist_pos -= 1;
					n = hist_copy(buf, hist_pos);
					lpos = n;
					repaint(buf, n, lpos, old);
				};
			} else if (c2 == ('B': u8)) {
				// Down: the command after this one.
				const old = lpos;
				if (hist_count > 0 && hist_pos + 1 < hist_count) {
					hist_pos += 1;
					n = hist_copy(buf, hist_pos);
				} else {
					hist_pos = hist_count;
					n = 0;
				};
				lpos = n;
				repaint(buf, n, lpos, old);
			} else if (c2 == ('C': u8)) {
				// Right.
				if (lpos < n) {
					lpos += 1;
					out("\x1b[C");
				};
			} else if (c2 == ('D': u8)) {
				// Left.
				if (lpos > 0) {
					lpos -= 1;
					out("\x1b[D");
				};
			};
			continue;
		};
		if (c == ('\n': u8) || c == ('\r': u8)) {
			rt::println("");
			return n;
		};
		if (c == 8 || c == 127) {
			// Backspace.
			if (lpos > 0) {
				const old = lpos;
				const at_end = old == n;
				for (let i = lpos; i < n; i += 1) {
					buf[i - 1] = buf[i];
				};
				n -= 1;
				lpos -= 1;
				if (at_end) {
					out("\b \b");
				} else {
					repaint(buf, n, lpos, old);
				};
			};
			continue;
		};
		if (c == ('\t': u8)) {
			complete(buf, &n, &lpos);
			continue;
		};
		if (c >= (' ': u8) && c < 0x7F) {
			if (n + 1 < len(buf)) {
				const old = lpos;
				const at_end = old == n;
				for (let i = n; i > lpos; i -= 1) {
					buf[i] = buf[i - 1];
				};
				buf[lpos] = c;
				n += 1;
				lpos += 1;
				if (at_end) {
					rt::putc(c);
				} else {
					repaint(buf, n, lpos, old);
				};
			};
		};
	};
};

// Waits for the next byte of an escape sequence. A lone escape is left
// behind, so the wait does not go on forever.
// tab completion: commands at line start, paths elsewhere
let compbuf: [1024]u8 = [0...];
let compnames: [24][96]u8 = [[0...]...];
let complens: [24]size = [0...];
let compn: size = 0;

fn comp_add(b: []u8) void = {
	if (compn >= 24) {
		return;
	};
	let n = 0z;
	for (let i = 0z; i < len(b) && n < 96; i += 1) {
		compnames[compn][n] = b[i];
		n += 1;
	};
	complens[compn] = n;
	compn += 1;
};

fn has_prefix_b(b: []u8, prefix: []u8) bool = {
	if (len(b) < len(prefix)) {
		return false;
	};
	for (let i = 0z; i < len(prefix); i += 1) {
		if (b[i] != prefix[i]) {
			return false;
		};
	};
	return true;
};

fn complete(buf: []u8, at: *size, pos: *size) void = {
	let start = *pos;
	for (start > 0 && buf[start - 1] != (' ': u8)
			&& buf[start - 1] != ('\t': u8)) {
		start -= 1;
	};
	const word = buf[start..*pos];
	compn = 0;
	if (start == 0) {
		for (let i = 0z; i < len(MANUAL); i += 1) {
			const nm = *(&MANUAL[i].name: *[]u8);
			if (has_prefix_b(nm, word)) {
				comp_add(nm);
			};
		};
		for (let i = 0z; i < extprog_count; i += 1) {
			const nm = namestr(extprog_names[i][..]);
			const nb = *(&nm: *[]u8);
			if (has_prefix_b(nb, word)) {
				comp_add(nb);
			};
		};
		const dn = rt::readdir("/mnt/apps", compbuf[..]);
		let from = 0z;
		for (let i = 0z; i <= dn; i += 1) {
			if (i == dn || compbuf[i] == ('\n': u8)) {
				const nm = compbuf[from..i];
				if (i > from && has_prefix_b(nm, word)
						&& len(app_path(nm)) > 0) {
					comp_add(nm);
				};
				from = i + 1;
			};
		};
	} else {
		let slash = NOBAR;
		for (let i = 0z; i < len(word); i += 1) {
			if (word[i] == ('/': u8)) {
				slash = i;
			};
		};
		let dir: []u8 = *(&".": *[]u8);
		let base = word;
		let prefix: []u8 = word[0..0];
		if (slash != NOBAR) {
			dir = if (slash == 0) *(&"/": *[]u8) else word[..slash];
			base = word[slash + 1..];
			prefix = word[..slash + 1];
		};
		const dn = rt::readdir(*(&dir: *str), compbuf[..]);
		let from = 0z;
		for (let i = 0z; i <= dn; i += 1) {
			if (i == dn || compbuf[i] == ('\n': u8)) {
				if (i > from) {
					const nm = compbuf[from..i];
					if (has_prefix_b(nm, base)) {
						let cand: [96]u8 = [0...];
						let cn = 0z;
						for (let j = 0z; j < len(prefix) && cn < 96; j += 1) {
							cand[cn] = prefix[j];
							cn += 1;
						};
						for (let j = 0z; j < len(nm) && cn < 96; j += 1) {
							cand[cn] = nm[j];
							cn += 1;
						};
						comp_add(cand[..cn]);
					};
				};
				from = i + 1;
			};
		};
	};
	if (compn == 0) {
		return;
	};
	// longest common prefix
	let common = complens[0];
	for (let k = 1z; k < compn; k += 1) {
		let m = 0z;
		for (m < common && m < complens[k]
				&& compnames[0][m] == compnames[k][m]) {
			m += 1;
		};
		common = m;
	};
	if (common > len(word)) {
		const add = common - len(word);
		if (*at + add >= len(buf)) {
			return;
		};
		for (let i = *at; i > *pos; i -= 1) {
			buf[i + add - 1] = buf[i - 1];
		};
		for (let i = 0z; i < add; i += 1) {
			buf[*pos + i] = compnames[0][len(word) + i];
		};
		*at += add;
		*pos += add;
		repaint(buf, *at, *pos, *pos - add);
		return;
	};
	if (compn == 1 && complens[0] == len(word)) {
		return;
	};
	// list choices, then redraw the line
	rt::println("");
	for (let k = 0z; k < compn; k += 1) {
		rt::write(compnames[k][..complens[k]]);
		rt::print("  ");
	};
	rt::println("");
	rt::print("ush> ");
	rt::write(buf[..*at]);
	for (let i = *pos; i < *at; i += 1) {
		out("\x1b[D");
	};
};

fn wait_byte() u8 = {
	for (let i = 0; i < 100; i += 1) {
		const c = rt::readchr();
		if (c != 0) {
			return c;
		};
		rt::cop();
	};
	return 0;
};

// Redraw line; back up by old_lpos to avoid erasing the prompt.
fn repaint(buf: []u8, n: size, lpos: size, old_lpos: size) void = {
	// Back to the start of the line, clear it, and print it again.
	for (let i = 0z; i < old_lpos; i += 1) {
		out("\x1b[D");
	};
	out("\x1b[K");
	rt::write(buf[..n]);
	for (let i = lpos; i < n; i += 1) {
		out("\x1b[D");
	};
};

// A string held in a fixed array, with the end marked by a zero.
fn namestr(b: []u8) str = {
	return *(&b[..namelen(b)]: *str);
};

fn namelen(b: []u8) size = {
	let n = 0z;
	for (n < len(b) && b[n] != 0) {
		n += 1;
	};
	return n;
};

// Copies a string into a fixed array, leaving room for the zero at the end.
fn copy_str(dst: []u8, src: []u8) void = {
	let n = 0z;
	for (let i = 0z; i < len(src) && n + 1 < len(dst); i += 1) {
		dst[n] = src[i];
		n += 1;
	};
	for (let i = n; i < len(dst); i += 1) {
		dst[i] = 0;
	};
};

// Where a character is in a string, or nowhere.
fn find_char(b: []u8, c: u8) size = {
	for (let i = 0z; i < len(b); i += 1) {
		if (b[i] == c) {
			return i;
		};
	};
	return NOFOUND;
};

// Makes a directory and any parent of it that is missing.
fn mkdir_p(path: []u8) bool = {
	const p = *(&path: *[]u8);
	let n = 0z;
	let i = 0z;
	if (len(p) > 0 && p[0] == ('/': u8)) {
		mktmp[0] = ('/': u8);
		n = 1;
		i = 1;
	};
	for (true) {
		let j = i;
		for (j < len(p) && p[j] != ('/': u8)) {
			j += 1;
		};
		if (j > i) {
			// The part is added to the path being made.
			if (n > 0 && mktmp[n - 1] != ('/': u8) && n + 1 < len(mktmp)) {
				mktmp[n] = ('/': u8);
				n += 1;
			};
			for (let k = i; k < j && n + 1 < len(mktmp); k += 1) {
				mktmp[n] = p[k];
				n += 1;
			};
			// A part that is already there is not a failure.
			if (!rt::exists(*(&mktmp[..n]: *str))) {
				if (!rt::mkdir(*(&mktmp[..n]: *str))) {
					return false;
				};
			};
		};
		if (j >= len(p)) {
			break;
		};
		i = j + 1;
	};
	return true;
};

let mktmp: [512]u8 = [0...];

// Removes a path and everything under it.
fn remove_tree(path: []u8, depth: size) bool = {
	if (depth >= MAXDEPTH) {
		return false;
	};
	if (!rt::isdir(*(&path: *str))) {
		return rt::remove(*(&path: *str));
	};
	let buf: [1024]u8 = [0...];
	const n = rt::readdir(*(&path: *str), buf[..]);
	let start = 0z;
	for (let i = 0z; i <= n; i += 1) {
		if (i == n || buf[i] == ('\n': u8)) {
			if (i > start) {
				const name = buf[start..i];
				const full = join_path(treepaths[depth % 2], path, name);
				if (!remove_tree(full, depth + 1)) {
					return false;
				};
			};
			start = i + 1;
		};
	};
	return rt::remove(*(&path: *str));
};

// A path made of a directory and a name in it, written into the given buffer.
fn join_path(buf: []u8, dir: []u8, name: []u8) []u8 = {
	let n = 0z;
	for (let i = 0z; i < len(dir) && n + 1 < len(buf); i += 1) {
		buf[n] = dir[i];
		n += 1;
	};
	if (n > 0 && buf[n - 1] != ('/': u8) && n + 1 < len(buf)) {
		buf[n] = ('/': u8);
		n += 1;
	};
	for (let i = 0z; i < len(name) && n < len(buf); i += 1) {
		buf[n] = name[i];
		n += 1;
	};
	return buf[..n];
};
