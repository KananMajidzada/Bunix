use lib;

const paragraphs: [_]str = [
	"p", "ul", "ol", "dl", "blockquote", "pre", "table", "form", "hr",
	"h1", "h2", "h3", "h4", "h5", "h6", "listing", "xmp",
];

const blocks: [_]str = [
	"div", "li", "tr", "dt", "dd", "center", "address", "section",
	"article", "header", "footer", "nav", "main", "aside", "figure",
	"figcaption", "caption", "fieldset", "option", "title", "body",
];

fn named(name: []u8, s: str) bool = lib::str_eq(name, bytes(s));

fn among(name: []u8, set: []str) bool = {
	for (let i = 0z; i < len(set); i += 1) {
		if (named(name, set[i])) {
			return true;
		};
	};
	return false;
};

fn keep(d: *doc, b: []u8) bool = {
	let i = 0z;
	for (i < len(b)) {
		let code = b[i]: u32;
		let n = 0z;
		if (b[i] == '&') {
			n = entity(b[i..], &code, false);
		};
		if (n == 0 || code >= 0x80) {
			code = b[i];
			n = 1;
		};
		if (append(d.refs, code: u8) is nomem) {
			return false;
		};
		i += n;
	};
	return true;
};

fn attr(tag: []u8, want: str) ([]u8 | void) = {
	let i = 0z;
	for (i < len(tag)) {
		for (i < len(tag) && (space(tag[i]) || tag[i] == '/')) {
			i += 1;
		};
		const from = i;
		for (i < len(tag) && !space(tag[i]) && tag[i] != '=') {
			i += 1;
		};
		const name = tag[from..i];
		for (i < len(tag) && space(tag[i])) {
			i += 1;
		};
		let value = tag[i..i];
		if (i < len(tag) && tag[i] == '=') {
			i += 1;
			for (i < len(tag) && space(tag[i])) {
				i += 1;
			};
			const quote = if (i < len(tag)
				&& (tag[i] == '"' || tag[i] == '\'')) tag[i] else 0u8;
			if (quote != 0) {
				i += 1;
			};
			const start = i;
			for (i < len(tag) && (if (quote != 0) tag[i] != quote
					else !space(tag[i]))) {
				i += 1;
			};
			value = tag[start..i];
			if (quote != 0) {
				i += 1;
			};
		};
		if (same(name, want)) {
			return value;
		};
	};
};

fn same(b: []u8, s: str) bool = {
	const w = bytes(s);
	if (len(b) != len(w)) {
		return false;
	};
	for (let i = 0z; i < len(w); i += 1) {
		if (lower(b[i]) != w[i]) {
			return false;
		};
	};
	return true;
};

fn tag_end(b: []u8) size = {
	let quote = 0u8;
	let first = len(b);
	for (let i = 1z; i < len(b); i += 1) {
		const c = b[i];
		if (c == '>') {
			if (quote == 0) {
				return i;
			};
			if (first == len(b)) {
				first = i;
			};
		} else if (quote != 0) {
			if (c == quote) {
				quote = 0;
			};
		} else if ((c == '"' || c == '\'') && b[i - 1] == '=') {
			quote = c;
		};
	};
	return first;
};

fn until(b: []u8, s: str) size = {
	const w = bytes(s);
	for (let i = 0z; i + len(w) <= len(b); i += 1) {
		if (same(b[i..i + len(w)], s)) {
			return i;
		};
	};
	return len(b);
};

fn anchor(d: *doc, name: []u8) void = {
	const from = len(d.refs);
	if (!keep(d, name) || append(d.names, link {
				at = here(d),
				from = from,
				to = len(d.refs),
			}) is nomem) {
		d.full = true;
	};
};

fn item(d: *doc) void = {
	const n = if (d.depth > 0) d.lists[d.depth - 1] else 0z;
	if (n == 0) {
		put(d, '*');
	} else {
		d.lists[d.depth - 1] = n + 1;
		let digits: [20]u8 = [0...];
		let i = len(digits);
		for (let v = n; v > 0; v /= 10) {
			i -= 1;
			digits[i] = '0' + (v % 10): u8;
		};
		for (i < len(digits)) {
			put(d, digits[i]);
			i += 1;
		};
		put(d, '.');
	};
	put(d, ' ');
	d.inside = true;
};

fn cell(d: *doc) void = {
	if (d.cells > 0) {
		d.gap = 0;
		d.space = false;
		put(d, '\t');
	};
	d.cells += 1;
	d.inside = true;
};

fn nest(d: *doc, first: size, opened: bool) void = {
	if (opened) {
		if (d.depth < len(d.lists)) {
			d.lists[d.depth] = first;
			d.depth += 1;
			d.cur.indent += 2;
		};
	} else if (d.depth > 0) {
		d.depth -= 1;
		d.cur.indent -= 2;
	};
};

fn measure(rest: []u8, name: str) size = {
	let v = 0u64;
	match (attr(rest, name)) {
	case let b: []u8 =>
		if (lib::number(b, &v) != len(b) || v > 8192) {
			v = 0;
		};
	case void => void;
	};
	return v: size;
};

fn show_image(d: *doc, rest: []u8) void = {
	let alt: []u8 = [];
	match (attr(rest, "alt")) {
	case let b: []u8 =>
		alt = b;
	case void =>
		if (d.cur.link != 0) {
			alt = bytes("image");
		};
	};
	match (attr(rest, "src")) {
	case let ref: []u8 =>
		picture(d, ref, alt, measure(rest, "width"),
			measure(rest, "height"));
	case void => void;
	};
};

fn start(d: *doc, name: []u8, rest: []u8) void = {
	match (attr(rest, "id")) {
	case let v: []u8 =>
		anchor(d, v);
	case void => void;
	};
	if (named(name, "a")) {
		match (attr(rest, "name")) {
		case let v: []u8 =>
			anchor(d, v);
		case void => void;
		};
		match (attr(rest, "href")) {
		case let v: []u8 =>
			open_link(d, v);
		case void => void;
		};
	} else if (named(name, "br")) {
		d.space = false;
		d.inside = false;
		if (d.gap < 2) {
			d.gap += 1;
		};
	} else if (named(name, "li")) {
		item(d);
	} else if (named(name, "ul")) {
		nest(d, 0, true);
	} else if (named(name, "ol")) {
		nest(d, 1, true);
	} else if (named(name, "blockquote")) {
		nest(d, 0, true);
	} else if (named(name, "tr")) {
		d.cells = 0;
	} else if (named(name, "td") || named(name, "th")) {
		cell(d);
	} else if (named(name, "pre") || named(name, "listing")) {
		d.pre = true;
	} else if (named(name, "hr")) {
		d.cur.style = RULE;
		put(d, ' ');
		d.cur.style = 0;
		gap(d, 1);
	} else if (named(name, "img")) {
		show_image(d, rest);
	} else if (named(name, "base")) {
		match (attr(rest, "href")) {
		case let v: []u8 =>
			d.base.from = len(d.refs);
			if (!keep(d, v)) {
				d.full = true;
			};
			d.base.to = len(d.refs);
		case void => void;
		};
	};
};

fn finish(d: *doc, name: []u8) void = {
	if (named(name, "a")) {
		close_link(d);
	} else if (named(name, "ul") || named(name, "ol")
			|| named(name, "blockquote")) {
		nest(d, 0, false);
	} else if (named(name, "pre") || named(name, "listing")) {
		d.pre = false;
	};
};

fn keep_title(d: *doc, b: []u8) void = {
	let i = 0z;
	let wide = false;
	let one: [1]u8 = [0];
	for (i < len(b)) {
		let code = b[i]: u32;
		let n = if (b[i] == '&') entity(b[i..], &code, true) else 0z;
		if (n == 0) {
			n = decode(b[i..], &code);
		};
		i += n;
		const s = ascii(code, one[..]);
		for (let k = 0z; k < len(s); k += 1) {
			if (s[k] == ' ') {
				wide = d.ntitle > 0;
				continue;
			};
			if (d.ntitle + 2 > len(d.title)) {
				return;
			};
			if (wide) {
				d.title[d.ntitle] = ' ';
				d.ntitle += 1;
				wide = false;
			};
			d.title[d.ntitle] = s[k];
			d.ntitle += 1;
		};
	};
};

fn tag(d: *doc, b: []u8) size = {
	if (len(b) < 2) {
		return 0;
	};
	if (b[1] == '!' || b[1] == '?') {
		const comment = len(b) > 3 && b[2] == '-' && b[3] == '-';
		const n = if (comment) until(b, "-->") + 3 else until(b, ">") + 1;
		return if (n > len(b)) len(b) else n;
	};
	const closing = b[1] == '/';
	const from = if (closing) 2z else 1z;
	if (from >= len(b) || !letter(b[from])) {
		return 0;
	};
	const end = tag_end(b);
	let to = from;
	for (to < end && (letter(b[to]) || digit(b[to]) < 10)) {
		to += 1;
	};
	const next = if (end < len(b)) end + 1 else len(b);
	let buf: [12]u8 = [0...];
	if (to - from > len(buf)) {
		return next;
	};
	for (let i = from; i < to; i += 1) {
		buf[i - from] = lower(b[i]);
	};
	const name = buf[..to - from];
	const rest = b[to..end];
	const big = among(name, paragraphs[..]);
	const nested = d.depth > 0 && (named(name, "ul") || named(name, "ol"));
	const row = !closing && (named(name, "li") || named(name, "tr"));
	if (big || among(name, blocks[..])) {
		if (closing || row) {
			d.inside = false;
		};
		if (d.gap > 0 && ((row && !d.first) || (nested && !closing))) {
			d.gap = 1;
		};
		if (row) {
			d.first = false;
		} else if (named(name, "table") || (big && !nested)) {
			d.first = !closing;
		};
		gap(d, if (big && !nested) 2 else 1);
		const heading = !closing && len(name) == 2 && name[0] == 'h'
			&& name[1] >= '1' && name[1] <= '6';
		style(d, if (heading) BOLD else 0);
	};
	if (closing) {
		finish(d, name);
		return next;
	};
	start(d, name, rest);
	if (d.pre && next < len(b) && b[next] == '\n' && named(name, "pre")) {
		return next + 1;
	};
	if (named(name, "script")) {
		return next + until(b[next..], "</script");
	};
	if (named(name, "style")) {
		return next + until(b[next..], "</style");
	};
	if (named(name, "title")) {
		const n = until(b[next..], "<");
		keep_title(d, b[next..next + n]);
		return next + n;
	};
	return next;
};

export fn parse(d: *doc, b: []u8) void = {
	let i = 0z;
	for (i < len(b)) {
		if (b[i] == '<') {
			const n = tag(d, b[i..]);
			if (n > 0) {
				i += n;
				continue;
			};
		};
		i += word(d, b[i..]);
	};
};
