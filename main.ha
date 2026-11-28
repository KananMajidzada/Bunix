use architecture;
use block;
use boot;
use console;
use debug;
use fb;
use fs;
use loader;
use mem;
use paging;
use rt;
use sched;
use shell;
use sound;
use sys;
use syscall;
use user;

// Compares one boot-command word with a name. The command line lives in
// firmware memory, not in a null-terminated Hare string, so this cannot use
// the shell's string helpers.
fn word_eq(v: []u8, word: str) bool = {
	const w = *(&word: *[]u8);
	if (len(v) != len(w)) {
		return false;
	};
	for (let i = 0z; i < len(v); i += 1) {
		if (v[i] != w[i]) {
			return false;
		};
	};
	return true;
};

fn on_fault(regs: *architecture::registers) uintptr = {
	if ((regs.cs & 3) == 3) {
		// A fault in user space is usually one address that was meant for
		// something else, and the decimal form says nothing about which.
		console::print("\nexception ");
		console::printnum(regs.vector);
		console::print(" at ");
		console::printnum(regs.rip);
		console::putc('\n');
		console::print("  rip=");
		console::printhex(regs.rip);
		console::print(" rsp=");
		console::printhex(regs.rsp);
		console::print(" rbp=");
		console::printhex(regs.rbp);
		console::print(" rdi=");
		console::printhex(regs.rdi);
		console::print(" rsi=");
		console::printhex(regs.rsi);
		console::print(" rax=");
		console::printhex(regs.rax);
		console::print(" cr2=");
		console::printhex(architecture::fault_address());
		console::putc('\n');
		console::println("killing user process");
		return sched::fault_kill();
	};
	debug::fault(regs);
};

// An interrupt may be the keyboard's, the card's, or one of the things
// added later. Each module looks at the line and ignores the ones that are
// not its own.
fn on_irq(vec: u64) void = {
	console::irq(vec);
	sound::audio_irq(vec);
};

export @symbol("main") fn main(mbi: uintptr) void = {
	if (mbi == 0) {
		debug::panic("no multiboot information");
	};

	// A mark on the serial line with the information the kernel was
	// given, to see that it arrived.
	architecture::outb(0x3F8, 0x21);
	architecture::outb(0x3F8, 0x0D);
	architecture::outb(0x3F8, 0x0A);
	const mb = boot::at(mbi);
	// A serial console can be asked for by name, and is used on its own when
	// the loader reports no framebuffer. Nothing in this path needs a screen
	// or a PS/2 controller, which is what a bring-up over a cable needs.
	const consoleopt = boot::option(mb, "console=");
	const serialopt = word_eq(consoleopt, "serial");
	console::set_serial_only(serialopt);
	let mem_mib = 0u64;
	if ((mb.flags & boot::FLAG_MMAP) != 0) {
		mem_mib = boot::available(mb) / (1024 * 1024);
	};

	console::println("initializing memory");
	mem::init(mb);
	loader::reserve();
	console::println("paging ready");
	paging::init();
	if (!serialopt) {
		console::println("setting up framebuffer");
		fb::init(mb);
		if (!fb::active()) {
			fb::vbe();
		};
	};
	// A loader with no video information is not necessarily headless: the
	// fallback above may still have found a card. Only when neither source
	// gives a framebuffer does the shell move entirely to the serial line.
	const headless = serialopt || !fb::active();
	console::configure(headless);
	if (headless) {
		console::println("console: serial only");
	} else {
		console::println("console: serial and screen");
	};

	if (!headless && fb::active()) {
		console::print("video:     ");
		console::printnum(fb::width());
		console::print("x");
		console::printnum(fb::height());
		console::println("");
	};

	console::print(sys::NAME);
	console::print(" ");
	console::println(sys::VERSION);
	console::println("");

	if ((mb.flags & boot::FLAG_MEMORY) != 0) {
		console::print("memory:    ");
		console::printnum(mb.mem_lower);
		console::print(" KiB low, ");
		console::printnum(mb.mem_upper);
		console::println(" KiB high");
	};

	if ((mb.flags & boot::FLAG_MMAP) != 0) {
		console::print("available: ");
		console::printnum(mem_mib);
		console::println(" MiB");
	};

	console::println("mounting filesystems");
	fs::init();
	console::println("probing audio");
	sound::audio_init();
	console::print("frames:    ");
	console::printnum(mem::free_frames());
	console::print(" free of ");
	console::printnum(mem::total_frames());
	console::println("");

	console::print("disk:      ");
	if (block::present_drive()) {
		console::print(block::model());
		console::print(", ");
		console::printnum(block::nsect());
		console::print(" sectors, ");
		console::print(block::table_name());
		if (block::is_removable()) {
			console::print(", removable");
		};
		console::println("");
	} else {
		console::println("none");
	};

	console::print("audio:     ");
	if (sound::audio_present()) {
		console::print("sb16, irq ");
		console::printnum(sound::audio_irq_line());
	} else {
		console::print("none");
	};
	console::println("");

	console::println("interrupts and timers");
	architecture::fault_hook = &on_fault;
	architecture::idt_init();
	architecture::pic_remap();
	architecture::timer_init();
	architecture::irq_hook = &on_irq;
	architecture::pic_unmask(0);
	if (headless) {
		console::println("no keyboard or pointer needed");
	} else {
		architecture::pic_unmask(1);
		console::keyboard_init();
	};
	if (sound::audio_present()) {
		architecture::pic_unmask(sound::audio_irq_line());
	};
	architecture::tss_init();
	sched::fpu_init();

	console::println("starting user init.");
	syscall::init();
	sched::start();
	architecture::sched_hook = &sched::tick;
	architecture::sti();

	// The window manager is a program too. It takes over the screen before
	// the shell starts writing into its first terminal. The boot command line
	// can name another one, so a new desktop can be tried without rebuilding
	// the kernel: wm=/mywm.
	const chosen = boot::option(mb, "wm=");
	let wm: str = if (len(chosen) > 0) *(&chosen: *str) else user::wm;
	if (headless && wm != "none" && wm != "shell") {
		wm = "none";
	};
	console::print("wm:        ");
	console::println(wm);
	if (wm != "none" && wm != "shell") {
		console::use_framebuffer(false);
	};
	if (wm == "none" || wm == "shell") {
		console::println("no desktop, starting shell only");
		const init_id = loader::run("/sh");
		sched::bind_shell(init_id, 0);
		console::println("No desktop started. Type 'install' to put Bunix on a disk.");
		shell::monitor(init_id);
	} else {
		// The kernel starts the first terminal's shell just after the desktop.
		// Tell this copy of the window manager not to start one itself. A copy
		// launched later from a shell has no such help, so it gets no flag and
		// opens its own shell in the first window.
		let wmcmd: [512]u8 = [0...];
		let n = 0z;
		const wmb = *(&wm: *[]u8);
		for (let i = 0z; i < len(wmb) && n + 1 < len(wmcmd); i += 1) {
			wmcmd[n] = wmb[i];
			n += 1;
		};
		const flag = " --init";
		const flb = *(&flag: *[]u8);
		for (let i = 0z; i < len(flb) && n + 1 < len(wmcmd); i += 1) {
			wmcmd[n] = flb[i];
			n += 1;
		};
		_ = loader::run(*(&wmcmd[..n]: *str));
		const init_id = loader::run("/sh");
		sched::bind_shell(init_id, 0);
		console::println("");
		shell::monitor(init_id);
	};
};
