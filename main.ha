use architecture;
use block;
use boot;
use console;
use debug;
use fb;
use fs;
use loader;
use mem;
use net;
use paging;
use rt;
use sched;
use shell;
use sound;
use sys;
use syscall;
use user;

// Boot words are not NUL-terminated Hare strings.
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
		// Print hex addresses; decimal hides which address faulted.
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

fn on_irq(vec: u64) void = {
	console::irq(vec);
	sound::audio_irq(vec);
};

export @symbol("main") fn main(mbi: uintptr) void = {
	if (mbi == 0) {
		debug::panic("no multiboot information");
	};

	architecture::outb(0x3F8, 0x21);
	architecture::outb(0x3F8, 0x0D);
	architecture::outb(0x3F8, 0x0A);
	const mb = boot::at(mbi);
	fs::set_cmdline(boot::cmdline(mb));
	// Serial-only bring-up needs no screen or PS/2 controller.
	const consoleopt = boot::option(mb, "console=");
	const serialopt = word_eq(consoleopt, "serial");

	// Copy wm= now: the multiboot buffer is fair game once paging is up.
	const wmopt = boot::option(mb, "wm=");
	let chosenbuf: [64]u8 = [0...];
	let chosenn = len(wmopt);
	if (chosenn > len(chosenbuf)) {
		chosenn = len(chosenbuf);
	};
	for (let i = 0z; i < chosenn; i += 1) {
		chosenbuf[i] = wmopt[i];
	};
	// Copy the config module (-initrd bunix.cfg) before paging: the
	// multiboot buffer is fair game once paging is up.
	let cfgbuf: [4096]u8 = [0...];
	let cfgn = 0z;
	const mod0 = boot::module_at(mb, 0);
	if (len(mod0) > 0 && len(mod0) <= len(cfgbuf)) {
		cfgn = len(mod0);
		for (let i = 0z; i < cfgn; i += 1) {
			cfgbuf[i] = mod0[i];
		};
	};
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
	if (cfgn > 0) {
		sys::config_parse(cfgbuf[..cfgn], true);
	};
	if (!serialopt) {
		console::println("setting up framebuffer");
		let havefb = false;
		const cw = sys::config_width();
		const ch = sys::config_height();
		if (cw != 0 && ch != 0) {
			havefb = fb::vbe_mode(cw: size, ch: size);
		};
		if (!havefb) {
			fb::init(mb);
			if (!fb::active()) {
				_ = fb::vbe();
			};
		};
	};
	// The VBE fallback may find a card even without loader video info.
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
	// A bunix.cfg on the boot disk fills in anything the module did not
	// set. Its resolution is not applied: the mode is already up (the
	// BIOS path cannot change it from protected mode at all).
	{
		let dbuf: [4096]u8 = [0...];
		const dn = fs::read("/mnt/bunix.cfg", dbuf[..]);
		if (dn > 0) {
			sys::config_parse(dbuf[..dn], false);
		};
	};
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

	console::print("net:       ");
	const netok = net::init();
	if (netok) {
		console::print("e1000 ");
		console::printnum((net::our_ip() >> 24): u64);
		console::print(".");
		console::printnum(((net::our_ip() >> 16) & 0xFF): u64);
		console::print(".");
		console::printnum(((net::our_ip() >> 8) & 0xFF): u64);
		console::print(".");
		console::printnum((net::our_ip() & 0xFF): u64);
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

	// wm=/mywm selects another desktop without rebuilding the kernel.
	// The config file's wm= is the fallback; cmdline wins over both.
	let cfgwm = sys::config_wm();
	let wm: str = if (chosenn > 0) *(&chosenbuf[..chosenn]: *str)
		else if (len(cfgwm) > 0) *(&cfgwm: *str) else user::wm;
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
		console::println("no desktop started. Type 'install' to put Bunix on a disk.");
		shell::monitor(init_id);
	} else {
		// --init tells the boot window manager not to start its own shell.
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
