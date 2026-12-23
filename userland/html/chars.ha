use lib;

const latin: str = "AAAAAAACEEEEIIIIDNOOOOOxOUUUUYTsaaaaaaaceeeeiiiidnooooo/ouuuuyty"
	"AaAaAaCcCcCcCcDdDdEeEeEeEeEeGgGgGgGgHhHhIiIiIiIiIiIiJjKkkLlLlLlL"
	"lLlNnNnNnnNnOoOoOoOoRrRrRrSsSsSsSsTtTtTtUuUuUuUuUuUuWwYyYZzZzZzs";

const names: [_](str, u32) = [
	("amp", '&'), ("lt", '<'), ("gt", '>'), ("quot", '"'),
	("nbsp", 0xA0), ("copy", 0xA9), ("reg", 0xAE), ("apos", '\''),
	("trade", 0x2122), ("hellip", 0x2026), ("mdash", 0x2014),
	("ndash", 0x2013), ("lsquo", 0x2018), ("rsquo", 0x2019),
	("sbquo", 0x201A), ("ldquo", 0x201C), ("rdquo", 0x201D),
	("bdquo", 0x201E), ("bull", 0x2022), ("middot", 0xB7),
	("laquo", 0xAB), ("raquo", 0xBB), ("times", 0xD7),
	("divide", 0xF7), ("deg", 0xB0), ("plusmn", 0xB1),
	("frac12", 0xBD), ("frac14", 0xBC), ("euro", 0x20AC),
	("pound", 0xA3), ("cent", 0xA2), ("yen", 0xA5), ("sect", 0xA7),
	("larr", 0x2190), ("uarr", 0x2191), ("rarr", 0x2192),
	("darr", 0x2193), ("szlig", 0xDF), ("aelig", 0xE6),
	("AElig", 0xC6), ("oelig", 0x153), ("OElig", 0x152),
	("shy", 0xAD), ("ensp", 0xA0), ("emsp", 0xA0), ("thinsp", 0xA0),
];

def LOOSE: size = 7;

const accents: [_]str = [
	"acute", "grave", "circ", "uml", "tilde", "cedil", "ring", "slash",
	"caron",
];

const windows: [_]u16 = [
	0x20AC, 0x81, 0x201A, 0x192, 0x201E, 0x2026, 0x2020, 0x2021,
	0x2C6, 0x2030, 0x160, 0x2039, 0x152, 0x8D, 0x17D, 0x8F,
	0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
	0x2DC, 0x2122, 0x161, 0x203A, 0x153, 0x9D, 0x17E, 0x178,
];

fn ascii(code: u32, one: []u8) []u8 = {
	let c = code;
	if (c >= 0x80 && c < 0xA0) {
		c = windows[c - 0x80];
	};
	if (c < 0x80) {
		one[0] = if (c < ' ' || c == 0x7F) ' ' else c: u8;
		return one[..1];
	};
	if (c >= 0xC0 && c < 0x180) {
		one[0] = bytes(latin)[c - 0xC0];
		return one[..1];
	};
	return bytes(switch (c) {
	case 0xA0 =>
		yield " ";
	case 0xA2 =>
		yield "c";
	case 0xA3 =>
		yield "GBP";
	case 0xA5 =>
		yield "JPY";
	case 0xA6 =>
		yield "|";
	case 0xA9 =>
		yield "(c)";
	case 0xAB, 0x2039 =>
		yield "<<";
	case 0xBB, 0x203A =>
		yield ">>";
	case 0xAD, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0xFEFF =>
		yield "";
	case 0xAE =>
		yield "(r)";
	case 0xB1 =>
		yield "+/-";
	case 0xB7, 0x2022, 0x25CF, 0x25A0 =>
		yield "*";
	case 0xBC =>
		yield "1/4";
	case 0xBD =>
		yield "1/2";
	case 0xBE =>
		yield "3/4";
	case 0x18F =>
		yield "E";
	case 0x259 =>
		yield "e";
	case 0x2010, 0x2011, 0x2012, 0x2013, 0x2212 =>
		yield "-";
	case 0x2014, 0x2015 =>
		yield "--";
	case 0x2018, 0x2019, 0x201A, 0x2032 =>
		yield "'";
	case 0x201C, 0x201D, 0x201E, 0x2033 =>
		yield "\"";
	case 0x2026 =>
		yield "...";
	case 0x20AC =>
		yield "EUR";
	case 0x2122 =>
		yield "(tm)";
	case 0x2190 =>
		yield "<-";
	case 0x2191 =>
		yield "^";
	case 0x2192 =>
		yield "->";
	case 0x2193 =>
		yield "v";
	case =>
		yield "?";
	});
};

fn decode(b: []u8, code: *u32) size = {
	const c = b[0];
	*code = c;
	if (c < 0xC2 || c > 0xF4) {
		return 1;
	};
	const n = if (c < 0xE0) 2z else if (c < 0xF0) 3z else 4z;
	if (len(b) < n) {
		return 1;
	};
	let v = (c & (0x7F >> n: u8)): u32;
	for (let i = 1z; i < n; i += 1) {
		if (b[i] & 0xC0 != 0x80) {
			return 1;
		};
		v = v << 6 | (b[i] & 0x3F);
	};
	*code = v;
	return n;
};

fn letter(c: u8) bool = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');

fn digit(c: u8) u32 = {
	if (c >= '0' && c <= '9') {
		return c - '0';
	};
	const l = lower(c);
	return if (l >= 'a' && l <= 'f') l - 'a' + 10 else 16;
};

fn lower(c: u8) u8 = if (c >= 'A' && c <= 'Z') c + 32 else c;

fn number(b: []u8, code: *u32) size = {
	let i = 2z;
	let radix = 10u32;
	if (len(b) > 2 && lower(b[2]) == 'x') {
		radix = 16;
		i = 3;
	};
	const first = i;
	let v = 0u32;
	for (i < len(b) && digit(b[i]) < radix) {
		if (v < 0x110000) {
			v = v * radix + digit(b[i]);
		};
		i += 1;
	};
	if (i == first) {
		return 0;
	};
	*code = v;
	return if (i < len(b) && b[i] == ';') i + 1 else i;
};

fn entity(b: []u8, code: *u32, loose: bool) size = {
	if (len(b) > 2 && b[1] == '#') {
		return number(b, code);
	};
	let n = 1z;
	for (n < len(b) && n < 10 && (letter(b[n]) || digit(b[n]) < 10)) {
		n += 1;
	};
	const name = b[1..n];
	const ended = n < len(b) && b[n] == ';';
	if (!ended && !loose) {
		return 0;
	};
	const most = if (ended) len(names) else LOOSE;
	for (let i = 0z; i < most; i += 1) {
		if (lib::str_eq(name, bytes(names[i].0))) {
			*code = names[i].1;
			return if (ended) n + 1 else n;
		};
	};
	for (let i = 0z; ended && i < len(accents); i += 1) {
		if (len(name) > 1 && lib::str_eq(name[1..], bytes(accents[i]))) {
			*code = name[0];
			return n + 1;
		};
	};
	return 0;
};
