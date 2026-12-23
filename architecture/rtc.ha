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

fn wait_ready() bool = {
	for (let i = 0z; i < 100000; i += 1) {
		if (!updating()) {
			return true;
		};
		io_wait();
	};
	return false;
};

fn bcd(v: u8) u64 = {
	return ((v >> 4) * 10 + (v & 0x0F)): u64;
};

fn days_in_month(year: u64, month: u64) u64 = {
	switch (month) {
	case 1, 3, 5, 7, 8, 10, 12 =>
		return 31;
	case 4, 6, 9, 11 =>
		return 30;
	case 2 =>
		const leap = (year % 4 == 0 && year % 100 != 0)
			|| (year % 400 == 0);
		return if (leap) 29 else 28;
	case =>
		return 0;
	};
};

export type clock = struct {
	year: u64,
	month: u64,
	day: u64,
	hour: u64,
	min: u64,
	sec: u64,
};

export fn clock_valid(c: clock) bool = {
	if (c.year < 2024 || c.year > 2099) {
		return false;
	};
	if (c.month < 1 || c.month > 12) {
		return false;
	};
	const dim = days_in_month(c.year, c.month);
	if (c.day < 1 || c.day > dim) {
		return false;
	};
	if (c.hour > 23 || c.min > 59 || c.sec > 59) {
		return false;
	};
	return true;
};

export fn read_clock() clock = {
	let sec = 0u8;
	let min = 0u8;
	let hour = 0u8;
	let day = 0u8;
	let month = 0u8;
	let year = 0u8;
	let regb = 0u8;
	let regd = 0u8;
	let stable = false;

	// Read twice to avoid a tick rolling fields between reads.
	for (let tries = 0z; tries < 16; tries += 1) {
		if (!wait_ready()) {
			return clock { year = 0, month = 0, day = 0,
				hour = 0, min = 0, sec = 0 };
		};
		sec = cmos(0x00);
		min = cmos(0x02);
		hour = cmos(0x04);
		day = cmos(0x07);
		month = cmos(0x08);
		year = cmos(0x09);
		regb = cmos(0x0B);
		regd = cmos(0x0D);
		if (!wait_ready()) {
			return clock { year = 0, month = 0, day = 0,
				hour = 0, min = 0, sec = 0 };
		};
		if (sec == cmos(0x00) && min == cmos(0x02)
				&& hour == cmos(0x04) && day == cmos(0x07)
				&& month == cmos(0x08) && year == cmos(0x09)) {
			stable = true;
			break;
		};
	};
	if (!stable || (regd & 0x80) == 0) {
		return clock { year = 0, month = 0, day = 0,
			hour = 0, min = 0, sec = 0 };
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
	const pm = (h & 0x80) != 0;
	let hr = h & 0x7F;
	if ((regb & 0x02) == 0) {
		if (pm && hr < 12) {
			hr += 12;
		} else if (!pm && hr == 12) {
			hr = 0;
		};
	};

	return clock {
		year = (y: u64) + 2000,
		month = mo: u64,
		day = d: u64,
		hour = hr: u64,
		min = mi: u64,
		sec = s: u64,
	};
};
