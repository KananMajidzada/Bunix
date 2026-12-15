use lib;
use rt;

// Prints a calendar month. With no arguments the month is the current one,
// from /proc/date. One argument is a month in the current year, unless it
// is too big to be a month, in which case it is a year and all twelve
// months are printed. Two arguments are a month and a year.
let monthnames: [12]str = ["January", "February", "March", "April", "May",
	"June", "July", "August", "September", "October", "November",
	"December"];
let datebuf: [64]u8 = [0...];

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	let year: u64 = 2000;
	let month: u64 = 1;
	// The current date arrives as "YYYY-MM-DD ..." in /proc/date; the
	// first two numbers in it are the year and the month.
	const dn = rt::readfile("/proc/date", datebuf[..]);
	let got = 0;
	let i = 0z;
	for (i < dn && got < 2) {
		for (i < dn && (datebuf[i] < ('0': u8) || datebuf[i] > ('9': u8))) {
			i += 1;
		};
		if (i >= dn) {
			break;
		};
		let v: u64 = 0;
		i += lib::number(datebuf[i..dn], &v);
		if (got == 0) {
			year = v;
		} else {
			month = v;
		};
		got += 1;
	};
	let whole_year = false;
	if (n == 1) {
		const v = value_of(words[0]);
		if (v >= 1 && v <= 12) {
			month = v;
		} else {
			year = v;
			whole_year = true;
		};
	} else if (n == 2) {
		month = value_of(words[0]);
		year = value_of(words[1]);
	} else if (n > 2) {
		rt::println("usage: cal [month [year]]");
		rt::exit_with(1);
	};
	if (month < 1 || month > 12 || year < 1) {
		rt::println("usage: cal [month [year]]");
		rt::exit_with(1);
	};
	if (whole_year) {
		for (let m: u64 = 1; m <= 12; m += 1) {
			if (m > 1) {
				rt::println("");
			};
			print_month(year, m);
		};
	} else {
		print_month(year, month);
	};
};

fn value_of(w: []u8) u64 = {
	let v: u64 = 0;
	if (lib::number(w, &v) != len(w)) {
		rt::println("usage: cal [month [year]]");
		rt::exit_with(1);
	};
	return v;
};

fn is_leap(y: u64) bool = {
	return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
};

fn days_in_month(y: u64, m: u64) u64 = {
	if (m == 2) {
		return if (is_leap(y)) 29 else 28;
	};
	if (m == 4 || m == 6 || m == 9 || m == 11) {
		return 30;
	};
	return 31;
};

// The weekday of the first of the month, 0 for Sunday, by counting days
// from the civil calendar (Howard Hinnant's algorithm). Working in signed
// arithmetic keeps the era calculation right for early years.
fn weekday(y: u64, m: u64) u64 = {
	let yy = y: i64;
	if (m <= 2) {
		yy -= 1;
	};
	let era: i64 = 0;
	if (yy >= 0) {
		era = yy / 400;
	} else {
		era = (yy - 399) / 400;
	};
	let yoe = yy - era * 400;
	let mp = ((m: i64) + 9) % 12;
	let doy = (153 * mp + 2) / 5;
	let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	let days = era * 146097 + doe - 719468;
	let wd = (days + 4) % 7;
	if (wd < 0) {
		wd += 7;
	};
	return wd: u64;
};

fn ndigits(v: u64) u64 = {
	if (v == 0) {
		return 1;
	};
	let c: u64 = 0;
	let x = v;
	for (x > 0) {
		c += 1;
		x /= 10;
	};
	return c;
};

// One month block: a centred title, the day names, then a row per week.
fn print_month(y: u64, m: u64) void = {
	const name = monthnames[(m - 1): size];
	const nb = *(&name: *[]u8);
	const total = len(nb): u64 + 1 + ndigits(y);
	let pad: u64 = 0;
	if (total < 20) {
		pad = (20 - total) / 2;
	};
	for (let i: u64 = 0; i < pad; i += 1) {
		rt::putc(' ');
	};
	rt::print(name);
	rt::putc(' ');
	rt::printnum(y);
	rt::println("");
	rt::println("Su Mo Tu We Th Fr Sa");
	let col = weekday(y, m);
	for (let c: u64 = 0; c < col; c += 1) {
		rt::print("   ");
	};
	let day: u64 = 1;
	const dim = days_in_month(y, m);
	for (day <= dim) {
		rt::putc(' ');
		if (day < 10) {
			rt::putc(' ');
		};
		rt::printnum(day);
		col += 1;
		day += 1;
		if (col == 7) {
			rt::println("");
			col = 0;
		};
	};
	if (col != 0) {
		rt::println("");
	};
};
