use lib;
use rt;

// A calculator. The words are joined into one expression and worked out
// with the usual precedence: parentheses, then * / %, then + -. Numbers
// may have a fractional part, and % is the remainder of truncating
// division. A whole-number result is printed as an integer.
let exprbuf: [1024]u8 = [0...];
let expr: []u8 = exprbuf[..0];
let lx = 0z;

export @symbol("main") fn main() void = {
	const a = rt::arg();
	const line = *(&a: *[]u8);
	let words: [lib::MAXWORDS][]u8 = [[]...];
	const n = lib::split(line, &words);
	if (n == 0) {
		rt::println("usage: calc <expression>");
		rt::exit_with(1);
	};
	let vlen = 0z;
	for (let i = 0z; i < n; i += 1) {
		if (i > 0 && vlen + 1 < len(exprbuf)) {
			exprbuf[vlen] = (' ': u8);
			vlen += 1;
		};
		for (let j = 0z; j < len(words[i]) && vlen < len(exprbuf); j += 1) {
			exprbuf[vlen] = words[i][j];
			vlen += 1;
		};
	};
	expr = exprbuf[..vlen];
	lx = 0;
	const v = parse_expr();
	skip_ws();
	if (lx != len(expr)) {
		fail("calc: syntax error");
	};
	print_result(v);
};

fn fail(msg: str) never = {
	rt::println(msg);
	rt::exit_with(1);
};

fn skip_ws() void = {
	for (lx < len(expr) && (expr[lx] == (' ': u8) || expr[lx] == ('\t': u8))) {
		lx += 1;
	};
};

fn parse_expr() f64 = {
	let v = parse_term();
	for (true) {
		skip_ws();
		if (lx >= len(expr)) {
			break;
		};
		if (expr[lx] == ('+': u8)) {
			lx += 1;
			v += parse_term();
		} else if (expr[lx] == ('-': u8)) {
			lx += 1;
			v -= parse_term();
		} else {
			break;
		};
	};
	return v;
};

fn parse_term() f64 = {
	let v = parse_factor();
	for (true) {
		skip_ws();
		if (lx >= len(expr)) {
			break;
		};
		if (expr[lx] == ('*': u8)) {
			lx += 1;
			v *= parse_factor();
		} else if (expr[lx] == ('/': u8)) {
			lx += 1;
			const r = parse_factor();
			if (r == 0.0) {
				fail("calc: division by zero");
			};
			v /= r;
		} else if (expr[lx] == ('%': u8)) {
			lx += 1;
			const r = parse_factor();
			if (r == 0.0) {
				fail("calc: division by zero");
			};
			// Truncating division first, then the remainder is what is
			// left when the whole part is multiplied back.
			let q = (v / r): i64;
			v = v - ((q: f64) * r);
		} else {
			break;
		};
	};
	return v;
};

fn parse_factor() f64 = {
	skip_ws();
	if (lx >= len(expr)) {
		fail("calc: syntax error");
	};
	const c = expr[lx];
	if (c == ('-': u8)) {
		lx += 1;
		return -parse_factor();
	};
	if (c == ('+': u8)) {
		lx += 1;
		return parse_factor();
	};
	if (c == ('(': u8)) {
		lx += 1;
		let v = parse_expr();
		skip_ws();
		if (lx >= len(expr) || expr[lx] != (')': u8)) {
			fail("calc: syntax error");
		};
		lx += 1;
		return v;
	};
	if ((c >= ('0': u8) && c <= ('9': u8)) || c == ('.': u8)) {
		return parse_number();
	};
	fail("calc: syntax error");
};

fn parse_number() f64 = {
	let v = 0.0;
	let any = false;
	for (lx < len(expr) && expr[lx] >= ('0': u8) && expr[lx] <= ('9': u8)) {
		let d: u64 = (expr[lx] - ('0': u8)): u64;
		v = v * 10.0 + (d: f64);
		lx += 1;
		any = true;
	};
	if (lx < len(expr) && expr[lx] == ('.': u8)) {
		lx += 1;
		let scale = 0.1;
		for (lx < len(expr) && expr[lx] >= ('0': u8) && expr[lx] <= ('9': u8)) {
			let d: u64 = (expr[lx] - ('0': u8)): u64;
			v += (d: f64) * scale;
			scale /= 10.0;
			lx += 1;
			any = true;
		};
	};
	if (!any) {
		fail("calc: syntax error");
	};
	return v;
};

// Whole numbers print without a fractional part. Anything else prints
// with six digits after the point, trailing zeros trimmed but one digit
// always kept.
fn print_result(v: f64) void = {
	if (v != v) {
		rt::println("nan");
		return;
	};
	let av = v;
	if (av < 0.0) {
		av = -av;
	};
	if (av < 1000000000000000.0 && av == ((av: i64): f64)) {
		if (v < 0.0) {
			rt::putc('-');
		};
		rt::printnum(av: u64);
		rt::println("");
		return;
	};
	if (v < 0.0) {
		rt::putc('-');
	};
	const ip = av: u64;
	rt::printnum(ip);
	let frac = av - (ip: f64);
	let digs: [6]u8 = [0...];
	for (let i = 0z; i < 6; i += 1) {
		frac *= 10.0;
		let d = frac: i64;
		if (d < 0) {
			d = 0;
		};
		if (d > 9) {
			d = 9;
		};
		digs[i] = ('0': u8) + (d: u8);
		frac -= d: f64;
	};
	let last = 6z;
	for (last > 1 && digs[last - 1] == ('0': u8)) {
		last -= 1;
	};
	rt::putc('.');
	rt::write(digs[..last]);
	rt::println("");
};
