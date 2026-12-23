// Kernel CSPRNG: NIST SP 800-90A HMAC_DRBG(SHA-256) seeded strictly from
// hardware entropy (RDSEED preferred, RDRAND fallback). Never falls back to
// a non-cryptographic PRNG.

fn cpu_rng_caps() u32;
fn hw_rdseed64(out: *u64) bool;
fn hw_rdrand64(out: *u64) bool;
fn rng_irq_save() u64;
fn rng_irq_restore(flags: u64) void;
fn rng_rdtsc() u64;
fn rng_zero(ptr: uintptr, n: size) void;

def CAP_RDRAND: u32 = 1;
def CAP_RDSEED: u32 = 2;

def RESEED_INTERVAL: u64 = 65536;
def MAX_CHUNK: size = 256;
def MAX_REQUEST: size = 1024 * 1024;

let rng_inited: bool = false;
let rng_ok: bool = false;
let rng_caps: u32 = 0;
let rng_src_id: u8 = 0; // 0 none, 1 rdrand, 2 rdseed
let rng_prev_hw: u64 = 0;
let rng_have_prev: bool = false;

let drbg_k: [32]u8 = [0...];
let drbg_v: [32]u8 = [0...];
let drbg_reseed: u64 = 0;

// FIPS 180-4 SHA-256
const sha_k: [64]u32 = [
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
	0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
	0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
	0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
	0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
	0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
	0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
	0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
	0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

type sha_ctx = struct {
	h: [8]u32,
	buf: [64]u8,
	nx: size,
	ln: u64,
};

fn rotr32(x: u32, n: u32) u32 = (x >> n) | (x << (32 - n));

fn sha_init(c: *sha_ctx) void = {
	c.h = [
		0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
		0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
	];
	c.nx = 0;
	c.ln = 0;
};

fn sha_block(c: *sha_ctx, p: []u8) void = {
	let w: [64]u32 = [0...];
	for (let i = 0z; i < 16; i += 1) {
		const j = i * 4;
		w[i] = ((p[j]: u32) << 24) | ((p[j + 1]: u32) << 16)
			| ((p[j + 2]: u32) << 8) | (p[j + 3]: u32);
	};
	for (let i = 16z; i < 64; i += 1) {
		const v1 = w[i - 2];
		const s1 = rotr32(v1, 17) ^ rotr32(v1, 19) ^ (v1 >> 10);
		const v2 = w[i - 15];
		const s0 = rotr32(v2, 7) ^ rotr32(v2, 18) ^ (v2 >> 3);
		w[i] = w[i - 16] + s0 + w[i - 7] + s1;
	};
	let a = c.h[0];
	let b = c.h[1];
	let d = c.h[3];
	let cc = c.h[2];
	let e = c.h[4];
	let f = c.h[5];
	let g = c.h[6];
	let h = c.h[7];
	for (let i = 0z; i < 64; i += 1) {
		const s1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
		const ch = (e & f) ^ ((~e) & g);
		const t1 = h + s1 + ch + sha_k[i] + w[i];
		const s0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
		const maj = (a & b) ^ (a & cc) ^ (b & cc);
		const t2 = s0 + maj;
		h = g;
		g = f;
		f = e;
		e = d + t1;
		d = cc;
		cc = b;
		b = a;
		a = t1 + t2;
	};
	c.h[0] += a;
	c.h[1] += b;
	c.h[2] += cc;
	c.h[3] += d;
	c.h[4] += e;
	c.h[5] += f;
	c.h[6] += g;
	c.h[7] += h;
	rng_zero(&w[0]: uintptr, len(w) * 4);
};

fn sha_update(c: *sha_ctx, data: []u8) void = {
	let i = 0z;
	c.ln += len(data): u64;
	if (c.nx > 0) {
		let take = 64 - c.nx;
		if (take > len(data)) {
			take = len(data);
		};
		for (let j = 0z; j < take; j += 1) {
			c.buf[c.nx + j] = data[j];
		};
		c.nx += take;
		i += take;
		if (c.nx == 64) {
			sha_block(c, c.buf[..]);
			c.nx = 0;
		};
	};
	for (i + 64 <= len(data)) {
		sha_block(c, data[i..i + 64]);
		i += 64;
	};
	for (i < len(data)) {
		c.buf[c.nx] = data[i];
		c.nx += 1;
		i += 1;
	};
};

fn sha_final(c: *sha_ctx, out: *[32]u8) void = {
	let bits = c.ln << 3;
	let pad: [64]u8 = [0...];
	pad[0] = 0x80;
	const n = if ((c.ln % 64) < 56) (56 - (c.ln % 64)): size
		else (120 - (c.ln % 64)): size;
	sha_update(c, pad[..n]);
	let lenb: [8]u8 = [0...];
	for (let i = 0z; i < 8; i += 1) {
		lenb[7 - i] = ((bits >> ((i * 8): u64)) & 0xFF): u8;
	};
	sha_update(c, lenb[..]);
	for (let i = 0z; i < 8; i += 1) {
		out[i * 4] = (c.h[i] >> 24): u8;
		out[i * 4 + 1] = (c.h[i] >> 16): u8;
		out[i * 4 + 2] = (c.h[i] >> 8): u8;
		out[i * 4 + 3] = c.h[i]: u8;
	};
	rng_zero(c: uintptr, size(sha_ctx));
};

fn hmac_sha256(key: []u8, p1: []u8, p2: []u8, p3: []u8, out: *[32]u8) void = {
	let kpad: [64]u8 = [0...];
	let inner: [32]u8 = [0...];
	let c = sha_ctx { h = [0...], buf = [0...], nx = 0, ln = 0 };
	if (len(key) > 64) {
		sha_init(&c);
		sha_update(&c, key);
		sha_final(&c, &inner);
		for (let i = 0z; i < 32; i += 1) {
			kpad[i] = inner[i];
		};
	} else {
		for (let i = 0z; i < len(key); i += 1) {
			kpad[i] = key[i];
		};
	};
	for (let i = 0z; i < 64; i += 1) {
		kpad[i] ^= 0x36;
	};
	sha_init(&c);
	sha_update(&c, kpad[..]);
	if (len(p1) > 0) {
		sha_update(&c, p1);
	};
	if (len(p2) > 0) {
		sha_update(&c, p2);
	};
	if (len(p3) > 0) {
		sha_update(&c, p3);
	};
	sha_final(&c, &inner);
	for (let i = 0z; i < 64; i += 1) {
		kpad[i] ^= 0x36 ^ 0x5C;
	};
	sha_init(&c);
	sha_update(&c, kpad[..]);
	sha_update(&c, inner[..]);
	sha_final(&c, out);
	rng_zero(&kpad[0]: uintptr, 64);
	rng_zero(&inner[0]: uintptr, 32);
};

// NIST SP 800-90A Section 10.1.2.2 HMAC_DRBG_Update
fn drbg_update(provided: []u8) void = {
	let sep0: [1]u8 = [0x00];
	let sep1: [1]u8 = [0x01];
	let empty: []u8 = [];
	let nk: [32]u8 = [0...];
	let nv: [32]u8 = [0...];
	hmac_sha256(drbg_k[..], drbg_v[..], sep0[..], provided, &nk);
	drbg_k = nk;
	hmac_sha256(drbg_k[..], drbg_v[..], empty[..], empty[..], &nv);
	drbg_v = nv;
	if (len(provided) > 0) {
		hmac_sha256(drbg_k[..], drbg_v[..], sep1[..], provided, &nk);
		drbg_k = nk;
		hmac_sha256(drbg_k[..], drbg_v[..], empty[..], empty[..], &nv);
		drbg_v = nv;
	};
	rng_zero(&nk[0]: uintptr, 32);
	rng_zero(&nv[0]: uintptr, 32);
};

fn hw_word(out: *u64) bool = {
	let v = 0u64;
	let got = false;
	if ((rng_caps & CAP_RDSEED) != 0) {
		if (hw_rdseed64(&v)) {
			got = true;
			if (rng_src_id == 0) {
				rng_src_id = 2;
			};
		};
	};
	if (!got && (rng_caps & CAP_RDRAND) != 0) {
		if (hw_rdrand64(&v)) {
			got = true;
			if (rng_src_id == 0) {
				rng_src_id = 1;
			};
		};
	};
	if (!got) {
		return false;
	};
	// Reject stuck hardware RNG output (repeated 64-bit word).
	if (rng_have_prev && v == rng_prev_hw) {
		return false;
	};
	rng_prev_hw = v;
	rng_have_prev = true;
	*out = v;
	return true;
};

fn collect_entropy(out: []u8) bool = {
	if (rng_caps == 0) {
		if (len(out) > 0) {
			rng_zero(&out[0]: uintptr, len(out));
		};
		return false;
	};
	let i = 0z;
	for (i < len(out)) {
		let w = 0u64;
		if (!hw_word(&w)) {
			rng_zero(&out[0]: uintptr, len(out));
			return false;
		};
		for (let j = 0z; j < 8 && i < len(out); j += 1) {
			out[i] = ((w >> ((j * 8): u64)) & 0xFF): u8;
			i += 1;
		};
	};
	return true;
};

fn drbg_reseed_locked() bool = {
	// 128 bytes when using RDRAND stirs past its internal buffer; 48+ bytes
	// covers 256-bit security strength plus 128-bit nonce.
	let seed: [128]u8 = [0...];
	let use_len = if ((rng_caps & CAP_RDSEED) != 0) 48z else 128z;
	if (!collect_entropy(seed[..use_len])) {
		return false;
	};
	drbg_update(seed[..use_len]);
	rng_zero(&seed[0]: uintptr, len(seed));
	drbg_reseed = 1;
	return true;
};

fn bytes_eq(a: []u8, b: []u8) bool = {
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

fn rng_selftest() bool = {
	let h: [32]u8 = [0...];
	let c = sha_ctx { h = [0...], buf = [0...], nx = 0, ln = 0 };
	const abc_s: str = "abc";
	sha_init(&c);
	sha_update(&c, *(&abc_s: *[]u8));
	sha_final(&c, &h);
	const want_sha: [32]u8 = [
		0xBA, 0x78, 0x16, 0xBF, 0x8F, 0x01, 0xCF, 0xEA,
		0x41, 0x41, 0x40, 0xDE, 0x5D, 0xAE, 0x22, 0x23,
		0xB0, 0x03, 0x61, 0xA3, 0x96, 0x17, 0x7A, 0x9C,
		0xB4, 0x10, 0xFF, 0x61, 0xF2, 0x00, 0x15, 0xAD,
	];
	if (!bytes_eq(h[..], want_sha[..])) {
		return false;
	};

	const key: [4]u8 = [0x4A, 0x65, 0x66, 0x65];
	const msg_s: str = "what do ya want for nothing?";
	hmac_sha256(key[..], *(&msg_s: *[]u8), [], [], &h);
	const want_hmac: [32]u8 = [
		0x5B, 0xDC, 0xC1, 0x46, 0xBF, 0x60, 0x75, 0x4E,
		0x6A, 0x04, 0x24, 0x26, 0x08, 0x95, 0x75, 0xC7,
		0x5A, 0x00, 0x3F, 0x08, 0x9D, 0x27, 0x39, 0x83,
		0x9D, 0xEC, 0x58, 0xB9, 0x64, 0xEC, 0x38, 0x43,
	];
	if (!bytes_eq(h[..], want_hmac[..])) {
		return false;
	};

	// Instantiate from a fixed entropy input, then two generate blocks.
	for (let i = 0z; i < 32; i += 1) {
		drbg_k[i] = 0x00;
		drbg_v[i] = 0x01;
	};
	const entropy: [16]u8 = [
		0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
		0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
	];
	drbg_update(entropy[..]);
	const want_k: [32]u8 = [
		0xBA, 0x0C, 0xB1, 0x07, 0x6A, 0x47, 0x46, 0x29,
		0x5A, 0x7D, 0xFE, 0x74, 0xE1, 0x99, 0x18, 0x12,
		0x3F, 0x2B, 0xD5, 0x09, 0xFB, 0x37, 0xDE, 0x7E,
		0xF0, 0xA1, 0x21, 0xB7, 0x49, 0x78, 0x16, 0x91,
	];
	if (!bytes_eq(drbg_k[..], want_k[..])) {
		return false;
	};
	let b1: [32]u8 = [0...];
	let b2: [32]u8 = [0...];
	const empty: []u8 = [];
	hmac_sha256(drbg_k[..], drbg_v[..], empty, empty, &b1);
	drbg_v = b1;
	hmac_sha256(drbg_k[..], drbg_v[..], empty, empty, &b2);
	const want_out: [64]u8 = [
		0x09, 0x94, 0x27, 0xD6, 0x19, 0x2F, 0x1B, 0x0A,
		0xB5, 0xA1, 0x31, 0x2E, 0xDF, 0x28, 0x0E, 0xEF,
		0x07, 0x53, 0x77, 0x6A, 0x58, 0x10, 0x62, 0x95,
		0x2C, 0xE0, 0x7A, 0x73, 0x7F, 0x79, 0xAE, 0x45,
		0x6E, 0x4F, 0xDE, 0xFC, 0x94, 0x82, 0x0F, 0x5F,
		0xC5, 0xF5, 0x17, 0xB5, 0xEB, 0x94, 0x4A, 0x59,
		0x07, 0x16, 0x90, 0x8B, 0xA9, 0xDE, 0xB9, 0x1B,
		0x48, 0xC3, 0x83, 0x2D, 0x72, 0xCD, 0x01, 0x1E,
	];
	if (!bytes_eq(b1[..], want_out[..32])
			|| !bytes_eq(b2[..], want_out[32..])) {
		return false;
	};

	// Without a hardware entropy source, entropy collection must fail and
	// must not leave usable-looking bytes behind.
	const saved = rng_caps;
	rng_caps = 0;
	let junk: [16]u8 = [0xFF...];
	const got = collect_entropy(junk[..]);
	rng_caps = saved;
	if (got) {
		return false;
	};
	for (let i = 0z; i < len(junk); i += 1) {
		if (junk[i] != 0) {
			return false;
		};
	};
	return true;
};

export fn rng_init() bool = {
	const flags = rng_irq_save();
	rng_inited = true;
	rng_caps = cpu_rng_caps();
	rng_src_id = 0;
	rng_ok = false;
	rng_have_prev = false;
	rng_prev_hw = 0;
	if (!rng_selftest()) {
		rng_irq_restore(flags);
		return false;
	};
	if (rng_caps == 0) {
		rng_irq_restore(flags);
		return false;
	};
	for (let i = 0z; i < 32; i += 1) {
		drbg_k[i] = 0x00;
		drbg_v[i] = 0x01;
	};
	if (!drbg_reseed_locked()) {
		rng_zero(&drbg_k[0]: uintptr, 32);
		rng_zero(&drbg_v[0]: uintptr, 32);
		rng_irq_restore(flags);
		return false;
	};
	rng_ok = true;
	rng_irq_restore(flags);
	return true;
};

export fn rng_ready() bool = {
	const flags = rng_irq_save();
	const ok = rng_ok;
	rng_irq_restore(flags);
	return ok;
};

export fn rng_source() str = {
	const flags = rng_irq_save();
	const s = rng_src_id;
	rng_irq_restore(flags);
	if (s == 2) {
		return "rdseed";
	};
	if (s == 1) {
		return "rdrand";
	};
	return "none";
};

fn drbg_generate_chunk(out: []u8) void = {
	let empty: []u8 = [];
	let tsc: [8]u8 = [0...];
	const t = rng_rdtsc();
	for (let i = 0z; i < 8; i += 1) {
		tsc[i] = ((t >> ((i * 8): u64)) & 0xFF): u8;
	};
	drbg_update(tsc[..]);
	let nv: [32]u8 = [0...];
	let off = 0z;
	for (off < len(out)) {
		hmac_sha256(drbg_k[..], drbg_v[..], empty[..], empty[..], &nv);
		drbg_v = nv;
		let take = 32z;
		if (take > len(out) - off) {
			take = len(out) - off;
		};
		for (let i = 0z; i < take; i += 1) {
			out[off + i] = drbg_v[i];
		};
		off += take;
	};
	drbg_update(tsc[..]);
	drbg_reseed += 1;
	rng_zero(&nv[0]: uintptr, 32);
	rng_zero(&tsc[0]: uintptr, 8);
};

// Fill buf with cryptographically secure random bytes. Returns false if the
// kernel CSPRNG has no hardware entropy source or reseeding failed.
export fn getrandom(buf: []u8) bool = {
	if (len(buf) == 0) {
		return true;
	};
	if (len(buf) > MAX_REQUEST) {
		return false;
	};
	const flags = rng_irq_save();
	if (!rng_inited) {
		rng_irq_restore(flags);
		_ = rng_init();
		const flags2 = rng_irq_save();
		if (!rng_ok) {
			rng_irq_restore(flags2);
			return false;
		};
		return getrandom_locked(buf, flags2);
	};
	if (!rng_ok) {
		rng_irq_restore(flags);
		return false;
	};
	return getrandom_locked(buf, flags);
};

fn getrandom_locked(buf: []u8, flags: u64) bool = {
	if (len(buf) == 0) {
		rng_irq_restore(flags);
		return true;
	};
	if (drbg_reseed >= RESEED_INTERVAL) {
		if (!drbg_reseed_locked()) {
			rng_ok = false;
			rng_zero(&drbg_k[0]: uintptr, 32);
			rng_zero(&drbg_v[0]: uintptr, 32);
			rng_irq_restore(flags);
			return false;
		};
	};
	let off = 0z;
	for (off < len(buf)) {
		let chunk = MAX_CHUNK;
		if (chunk > len(buf) - off) {
			chunk = len(buf) - off;
		};
		if (drbg_reseed >= RESEED_INTERVAL) {
			if (!drbg_reseed_locked()) {
				rng_ok = false;
				rng_zero(&drbg_k[0]: uintptr, 32);
				rng_zero(&drbg_v[0]: uintptr, 32);
				rng_zero(&buf[0]: uintptr, off);
				rng_irq_restore(flags);
				return false;
			};
		};
		drbg_generate_chunk(buf[off..off + chunk]);
		off += chunk;
	};
	rng_irq_restore(flags);
	return true;
};
