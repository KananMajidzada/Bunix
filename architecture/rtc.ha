def CMOS_ADDR: u16 = 0x70;
def CMOS_DATA: u16 = 0x71;

fn cmos(reg: u8) u8 = {
	outb(CMOS_ADDR, reg);
	return inb(CMOS_DATA);
};

fn updating() bool = {
	outb(CMOS_ADDR, 0x0A);
	return (inb(CMOS_DATA) & 0x80) != 0;
};

fn bcd(v: u8) u64 = {
	return ((v >> 4) * 10 + (v & 0x0F)): u64;
};

export type clock = struct {
	year: u64,
	month: u64,
	day: u64,
	hour: u64,
	min: u64,
	sec: u64,
};

export fn read_clock() clock = {
	for (updating()) {
		io_wait();
	};
	let sec = cmos(0x00);
	let min = cmos(0x02);
	let hour = cmos(0x04);
	let day = cmos(0x07);
	let month = cmos(0x08);
	let year = cmos(0x09);
	const regb = cmos(0x0B);

	// Read twice to avoid a tick between fields.
	let sec2 = sec;
	let min2 = min;
	let hour2 = hour;
	let day2 = day;
	let month2 = month;
	let year2 = year;
	for (sec != sec2 || min != min2 || hour != hour2 || day != day2
			|| month != month2 || year != year2) {
		sec = sec2;
		min = min2;
		hour = hour2;
		day = day2;
		month = month2;
		year = year2;
		for (updating()) {
			io_wait();
		};
		sec2 = cmos(0x00);
		min2 = cmos(0x02);
		hour2 = cmos(0x04);
		day2 = cmos(0x07);
		month2 = cmos(0x08);
		year2 = cmos(0x09);
	};

	let s = sec;
	let mi = min;
	let h = hour;
	let d = day;
	let mo = month;
	let y = year;
	if ((regb & 0x04) == 0) {
		s = bcd(s): u8;
		mi = bcd(mi): u8;
		h = ((h & 0x80) | (bcd(h & 0x7F): u8));
		d = bcd(d): u8;
		mo = bcd(mo): u8;
		y = bcd(y): u8;
	};
	if ((regb & 0x02) == 0 && (h & 0x80) != 0) {
		h = (((h & 0x7F) + 12) % 24): u8;
	};

	let full_year = (y: u64) + 2000;
	if (full_year < 2020) {
		full_year += 100;
	};
	return clock {
		year = full_year,
		month = mo: u64,
		day = d: u64,
		hour = (h & 0x7F): u64,
		min = mi: u64,
		sec = s: u64,
	};
};
