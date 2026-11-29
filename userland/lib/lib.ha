// Shared helpers for user programs. Args arrive without argv[0].

export fn first_space(b: []u8) size = {
	for (let i = 0z; i < len(b); i += 1) {
		if (b[i] == (' ': u8)) {
			return i;
		};
	};
	return len(b);
};

export fn contains(hay: []u8, needle: []u8) bool = {
	if (len(needle) == 0) {
		return true;
	};
	if (len(needle) > len(hay)) {
		return false;
	};
	for (let i = 0z; i + len(needle) <= len(hay); i += 1) {
		let ok = true;
		for (let j = 0z; j < len(needle); j += 1) {
			if (hay[i + j] != needle[j]) {
				ok = false;
				break;
			};
		};
		if (ok) {
			return true;
		};
	};
	return false;
};

export fn str_eq(a: []u8, b: []u8) bool = {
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

export def MAXWORDS: size = 16;
export def WORDLEN: size = 512;

// Split words live here; quotes are stripped from the copied words.
let wordbuf: [MAXWORDS][WORDLEN]u8 = [[0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...], [0...], [0...], [0...], [0...],
	[0...], [0...], [0...], [0...]];

export fn split(b: []u8, words: *[MAXWORDS][]u8) size = {
	let n = 0z;
	let i = 0z;
	let quote = 0u8;
	for (true) {
		for (i < len(b) && quote == 0
				&& (b[i] == (' ': u8) || b[i] == ('\t': u8))) {
			i += 1;
		};
		if (i >= len(b) || n >= MAXWORDS) {
			break;
		};
		let w = 0z;
		for (true) {
			if (i >= len(b)) {
				break;
			};
			const c = b[i];
			if (quote != 0) {
				if (c == quote) {
					quote = 0;
					i += 1;
					continue;
				};
				if (w < WORDLEN) {
					wordbuf[n][w] = c;
					w += 1;
				};
				i += 1;
				continue;
			};
			if (c == ('"': u8) || c == ('\'': u8)) {
				quote = c;
				i += 1;
				continue;
			};
			if (c == (' ': u8) || c == ('\t': u8)) {
				break;
			};
			if (w < WORDLEN) {
				wordbuf[n][w] = c;
				w += 1;
			};
			i += 1;
		};
		words[n] = wordbuf[n][..w];
		n += 1;
	};
	return n;
};

export fn has_prefix(b: []u8, p: []u8) bool = {
	if (len(p) > len(b)) {
		return false;
	};
	for (let i = 0z; i < len(p); i += 1) {
		if (b[i] != p[i]) {
			return false;
		};
	};
	return true;
};

// Returns bytes consumed; 0 means no number.
export fn number(b: []u8, value: *u64) size = {
	let n = 0u64;
	let i = 0z;
	for (true) {
		if (i >= len(b) || b[i] < ('0': u8) || b[i] > ('9': u8)) {
			break;
		};
		n = n * 10 + ((b[i] - ('0': u8)): u64);
		i += 1;
	};
	if (i == 0) {
		return 0;
	};
	*value = n;
	return i;
};

export fn has_star(b: []u8) bool = {
	for (let i = 0z; i < len(b); i += 1) {
		if (b[i] == ('*': u8)) {
			return true;
		};
	};
	return false;
};

// * matches any run of characters.
export fn matches(name: []u8, pat: []u8) bool = {
	const NOSTAR: size = ~0z;
	let ni = 0z;
	let pi = 0z;
	// Backtrack point for the last *.
	let star: size = NOSTAR;
	let mark = 0z;
	for (true) {
		if (pi == len(pat) && ni == len(name)) {
			return true;
		};
		if (pi < len(pat) && pat[pi] == ('*': u8)) {
			star = pi;
			mark = ni;
			pi += 1;
			continue;
		};
		if (pi < len(pat) && ni < len(name) && pat[pi] == name[ni]) {
			pi += 1;
			ni += 1;
			continue;
		};
		if (star != NOSTAR && mark < len(name)) {
			mark += 1;
			ni = mark;
			pi = star + 1;
			continue;
		};
		return false;
	};
};
