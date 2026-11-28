use architecture;
use fb;

def MEM: uintptr = 0xB8000;
def COLS: size = 80;
def ROWS: size = 25;

// A framebuffer is larger than the old text buffer, so the text grid is sized
// from the mode the card actually set. The spare capacity costs a few pages of
// kernel memory and lets one grid serve any mode the boot loader hands us.
def FBMAXCOLS: size = 256;
def FBMAXROWS: size = 128;

def ATTR: u16 = 0x7000;

let row: size = 0;
let col: size = 0;
// A mode set by VESA has no text buffer at 0xB8000. When there is no window
// manager to draw for us, the same characters are painted into the linear
// framebuffer instead, so a disk boot shows its shell on the screen too.
let fbtext = false;
let fbcols: size = 0;
let fbrows: size = 0;
let chars: [ROWS * COLS]u8 = [0...];
let fbchars: [FBMAXCOLS * FBMAXROWS]u8 = [0...];

fn cell(y: size, x: size) *u16 = {
	return (MEM + 2 * (y * COLS + x): uintptr): *u16;
};

fn cols() size = {
	if (fbtext) {
		return fbcols;
	};
	return COLS;
};

fn rows() size = {
	if (fbtext) {
		return fbrows;
	};
	return ROWS;
};

// The light background and dark ink are the same as the VGA text console's
// 0x70 attribute: a pale sheet with black letters on it.
fn setch(y: size, x: size, ch: u8) void = {
	if (fbtext) {
		if (y < fbrows && x < fbcols) {
			fbchars[y * fbcols + x] = ch;
			const px = x * fb::CW;
			const py = y * fb::CH;
			fb::cell(px, py, ch, fb::BLACK, fb::WHITE);
			fb::present_rect(px, py, fb::CW, fb::CH);
		};
		return;
	};
	if (y < ROWS && x < COLS) {
		*cell(y, x) = ATTR | (ch: u16);
		chars[y * COLS + x] = ch;
	};
};

fn readch(y: size, x: size) u8 = {
	if (fbtext) {
		if (y < fbrows && x < fbcols) {
			return fbchars[y * fbcols + x];
		};
		return ' ': u8;
	};
	if (y < ROWS && x < COLS) {
		return chars[y * COLS + x];
	};
	return ' ': u8;
};

fn repaint() void = {
	if (!fbtext) {
		return;
	};
	let y = 0z;
	for (y < fbrows) {
		let x = 0z;
		for (x < fbcols) {
			fb::cell(x * fb::CW, y * fb::CH,
				fbchars[y * fbcols + x], fb::BLACK, fb::WHITE);
			x += 1;
		};
		y += 1;
	};
	fb::present();
};

// Switches the text console onto the framebuffer. The window manager turns it
// back off before it takes over the screen.
export fn vga_use_framebuffer(on: bool) void = {
	fbtext = on && fb::active();
	if (!fbtext) {
		return;
	};
	fbcols = fb::width() / fb::CW;
	fbrows = fb::height() / fb::CH;
	if (fbcols > FBMAXCOLS) {
		fbcols = FBMAXCOLS;
	};
	if (fbrows > FBMAXROWS) {
		fbrows = FBMAXROWS;
	};
	for (let i = 0z; i < FBMAXCOLS * FBMAXROWS; i += 1) {
		fbchars[i] = ' ': u8;
	};
	row = 0;
	col = 0;
	vga_clear();
};

export fn vga_init() void = {
	architecture::outb(0x3C8, 7);
	architecture::outb(0x3C9, 0x3F);
	architecture::outb(0x3C9, 0x3F);
	architecture::outb(0x3C9, 0x3F);
	vga_clear();
};

export fn vga_clear() void = {
	for (let y = 0z; y < ROWS; y += 1) {
		for (let x = 0z; x < COLS; x += 1) {
			*cell(y, x) = ATTR | (' ': u16);
			chars[y * COLS + x] = ' ': u8;
		};
	};
	if (fbtext) {
		for (let i = 0z; i < FBMAXCOLS * FBMAXROWS; i += 1) {
			fbchars[i] = ' ': u8;
		};
		fb::fill(0, 0, fb::width(), fb::height(), fb::WHITE);
		fb::present();
	};
	row = 0;
	col = 0;
	sync_cursor();
};

// The size of the console, so a program can lay itself out to fit. In a
// framebuffer console that is the whole display, not the old 80 by 25 sheet.
export fn vga_rows() size = return rows();

export fn vga_cols() size = return cols();

// Blanks from the cursor to the end of the line.
fn erase_line_to_end() void = {
	for (let x = col; x < cols(); x += 1) {
		setch(row, x, ' ': u8);
	};
};

// Blanks from the cursor to the end of the screen.
fn erase_display_to_end() void = {
	erase_line_to_end();
	for (let y = row + 1; y < rows(); y += 1) {
		for (let x = 0z; x < cols(); x += 1) {
			setch(y, x, ' ': u8);
		};
	};
};

fn move_cursor(r: size, c: size) void = {
	if (r < rows()) {
		row = r;
	};
	if (c < cols()) {
		col = c;
	};
	sync_cursor();
};

// An escape sequence arrives one byte at a time and only means something once it
// is put back together. This is the whole of the terminal's control language:
// enough for a full-screen program to place the cursor and clear a line, which
// is what an editor needs to draw itself.
let state: int = 0;      // 0 plain text, 1 saw ESC, 2 collecting a CSI
let param: [16]u8 = [0...];
let nparam: size = 0;

fn handle_csi(final: u8) void = {
	let a = 0z;
	let b = 0z;
	let seen = 0;
	for (let i = 0z; i < nparam; i += 1) {
		const ch = param[i];
		if (ch == (';': u8)) {
			seen += 1;
			continue;
		};
		if (seen == 0) {
			a = a * 10 + (ch - ('0': u8));
		} else {
			b = b * 10 + (ch - ('0': u8));
		};
	};
	if (final == ('H': u8) || final == ('f': u8)) {
		// Cursor position, one based, and a missing number means one.
		move_cursor(if (a > 0) a - 1 else 0, if (b > 0) b - 1 else 0);
	} else if (final == ('J': u8)) {
		if (a == 2) {
			vga_clear();
		} else {
			erase_display_to_end();
		};
	} else if (final == ('K': u8)) {
		erase_line_to_end();
	} else if (final == ('A': u8)) {
		if (row > 0) {
			row -= 1;
			sync_cursor();
		};
	} else if (final == ('B': u8)) {
		if (row + 1 < rows()) {
			row += 1;
			sync_cursor();
		};
	} else if (final == ('C': u8)) {
		if (col + 1 < cols()) {
			col += 1;
			sync_cursor();
		};
	} else if (final == ('D': u8)) {
		if (col > 0) {
			col -= 1;
			sync_cursor();
		};
	};
	// Anything else, colour and the like, is left alone.
};

export fn vga_putc(ch: u8) void = {
	if (state == 1) {
		state = 0;
		if (ch == ('[': u8)) {
			state = 2;
			nparam = 0;
		};
		return;
	};
	if (state == 2) {
		if ((ch >= ('0': u8) && ch <= ('9': u8)) || ch == (';': u8)) {
			if (nparam < len(param)) {
				param[nparam] = ch;
				nparam += 1;
			};
			return;
		};
		state = 0;
		handle_csi(ch);
		return;
	};
	if (ch == 0x1B) {
		state = 1;
		return;
	};
	if (ch == '\n': u8) {
		row += 1;
		col = 0;
	} else if (ch == '\r': u8) {
		col = 0;
	} else if (ch == '\b': u8) {
		if (col > 0) {
			col -= 1;
		} else if (row > 0) {
			row -= 1;
			col = cols() - 1;
		};
	} else {
		setch(row, col, ch);
		col += 1;
	};
	if (col >= cols()) {
		col = 0;
		row += 1;
	};
	if (row >= rows()) {
		scroll();
	};
	sync_cursor();
};

fn scroll() void = {
	if (fbtext) {
		for (let y = 1z; y < fbrows; y += 1) {
			for (let x = 0z; x < fbcols; x += 1) {
				fbchars[(y - 1) * fbcols + x] = fbchars[y * fbcols + x];
			};
		};
		for (let x = 0z; x < fbcols; x += 1) {
			fbchars[(fbrows - 1) * fbcols + x] = ' ': u8;
		};
		repaint();
	} else {
		for (let y = 1z; y < ROWS; y += 1) {
			for (let x = 0z; x < COLS; x += 1) {
				chars[(y - 1) * COLS + x] = readch(y, x);
				*cell(y - 1, x) = ATTR | (chars[y * COLS + x]: u16);
			};
		};
		for (let x = 0z; x < COLS; x += 1) {
			chars[(ROWS - 1) * COLS + x] = ' ': u8;
			*cell(ROWS - 1, x) = ATTR | (' ': u16);
		};
	};
	row = rows() - 1;
};

fn sync_cursor() void = {
	const pos = row * cols() + col;
	architecture::outb(0x3D4, 0x0F);
	architecture::outb(0x3D5, (pos & 0xFF): u8);
	architecture::outb(0x3D4, 0x0E);
	architecture::outb(0x3D5, ((pos >> 8) & 0xFF): u8);
};
