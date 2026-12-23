#include <bearssl.h>
#include <string.h>

#define MAXANCHOR 256

void *memcpy(void *dst, const void *src, size_t n)
{
	void *d = dst;

	__asm__ volatile("rep movsb" : "+D"(d), "+S"(src), "+c"(n) : : "memory");
	return dst;
}

void *memmove(void *dst, const void *src, size_t n)
{
	unsigned char *d = dst;
	const unsigned char *s = src;

	if (d <= s || d >= s + n)
		return memcpy(dst, src, n);
	while (n-- > 0)
		((volatile unsigned char *)d)[n] = s[n];
	return dst;
}

void *memset(void *dst, int c, size_t n)
{
	void *d = dst;

	__asm__ volatile("rep stosb" : "+D"(d), "+c"(n) : "a"(c) : "memory");
	return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
	const unsigned char *x = a, *y = b;

	for (; n > 0; n--, x++, y++)
		if (*x != *y)
			return *x - *y;
	return 0;
}

int strcmp(const char *a, const char *b)
{
	while (*a && *a == *b) {
		a++;
		b++;
	}
	return (unsigned char)*a - (unsigned char)*b;
}

size_t strlen(const char *s)
{
	size_t n = 0;

	while (s[n])
		n++;
	return n;
}

struct store {
	br_x509_trust_anchor ta[MAXANCHOR];
	size_t n;
	unsigned char *arena;
	size_t used, cap;
	br_pem_decoder_context pem;
	br_x509_decoder_context cert;
	size_t dn;
	int in, bad;
};

struct tls {
	br_ssl_client_context cc;
	br_x509_minimal_context xc;
	br_sslio_context io;
	unsigned char buf[BR_SSL_BUFSIZE_BIDI];
};

_Static_assert(sizeof(br_sha256_context) <= 128, "tls.ha hash size");

void tls_hash_init(br_sha256_context *h) { br_sha256_init(h); }
void tls_hash_add(br_sha256_context *h, const void *p, size_t n)
{
	br_sha256_update(h, p, n);
}
void tls_hash_sum(br_sha256_context *h, void *out) { br_sha256_out(h, out); }

size_t tls_store_size(void) { return sizeof(struct store); }
size_t tls_size(void) { return sizeof(struct tls); }

static unsigned char *keep(struct store *s, const void *data, size_t n)
{
	unsigned char *p = s->arena + s->used;

	if (n > s->cap - s->used) {
		s->bad = 1;
		return p;
	}
	memcpy(p, data, n);
	s->used += n;
	return p;
}

static void put_dn(void *ctx, const void *data, size_t n)
{
	keep(ctx, data, n);
}

static void put_cert(void *ctx, const void *data, size_t n)
{
	struct store *s = ctx;

	br_x509_decoder_push(&s->cert, data, n);
}

static void end_cert(struct store *s)
{
	br_x509_pkey *key = br_x509_decoder_get_pkey(&s->cert);
	br_x509_trust_anchor *ta = &s->ta[s->n];

	if (key == NULL || !br_x509_decoder_isCA(&s->cert) || s->bad) {
		s->used = s->dn;
		s->bad = 0;
		return;
	}
	ta->dn.data = s->arena + s->dn;
	ta->dn.len = s->used - s->dn;
	ta->flags = BR_X509_TA_CA;
	ta->pkey = *key;
	if (key->key_type == BR_KEYTYPE_RSA) {
		ta->pkey.key.rsa.n = keep(s, key->key.rsa.n, key->key.rsa.nlen);
		ta->pkey.key.rsa.e = keep(s, key->key.rsa.e, key->key.rsa.elen);
	} else {
		ta->pkey.key.ec.q = keep(s, key->key.ec.q, key->key.ec.qlen);
	}
	if (s->bad) {
		s->used = s->dn;
		s->bad = 0;
		return;
	}
	s->n++;
}

void tls_store_init(struct store *s, unsigned char *arena, size_t cap)
{
	memset(s, 0, sizeof *s);
	s->arena = arena;
	s->cap = cap;
	br_pem_decoder_init(&s->pem);
}

size_t tls_store_feed(struct store *s, const unsigned char *p, size_t n)
{
	while (n > 0) {
		size_t k = br_pem_decoder_push(&s->pem, p, n);

		p += k;
		n -= k;
		switch (br_pem_decoder_event(&s->pem)) {
		case BR_PEM_BEGIN_OBJ:
			s->in = s->n < MAXANCHOR && strcmp(
				br_pem_decoder_name(&s->pem), "CERTIFICATE") == 0;
			br_pem_decoder_setdest(&s->pem, s->in ? put_cert : 0, s);
			s->dn = s->used;
			br_x509_decoder_init(&s->cert, put_dn, s);
			break;
		case BR_PEM_END_OBJ:
			if (s->in)
				end_cert(s);
			s->in = 0;
			break;
		case BR_PEM_ERROR:
			s->used = s->in ? s->dn : s->used;
			s->in = 0;
			br_pem_decoder_init(&s->pem);
			break;
		}
	}
	return s->n;
}

int tls_start(struct tls *t, struct store *s, const char *host,
	uint32_t days, uint32_t secs, const void *seed, size_t seedlen,
	int (*rd)(void *, unsigned char *, size_t),
	int (*wr)(void *, const unsigned char *, size_t), void *ctx)
{
	static const uint16_t suites[] = {
		BR_TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256,
		BR_TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
		BR_TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
		BR_TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
		BR_TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
		BR_TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
	};
	static const struct { int id; const br_hash_class *hc; } hashes[] = {
		{ br_sha256_ID, &br_sha256_vtable },
		{ br_sha384_ID, &br_sha384_vtable },
		{ br_sha512_ID, &br_sha512_vtable },
	};
	br_ssl_engine_context *eng = &t->cc.eng;

	br_ssl_client_zero(&t->cc);
	br_ssl_engine_set_versions(eng, BR_TLS12, BR_TLS12);
	br_ssl_engine_set_suites(eng, suites, sizeof suites / sizeof *suites);
	br_ssl_client_set_default_rsapub(&t->cc);
	br_ssl_engine_set_default_rsavrfy(eng);
	br_ssl_engine_set_default_ecdsa(eng);
	br_ssl_engine_set_default_aes_gcm(eng);
	br_ssl_engine_set_default_chapol(eng);
	br_ssl_engine_set_prf_sha256(eng, &br_tls12_sha256_prf);
	br_ssl_engine_set_prf_sha384(eng, &br_tls12_sha384_prf);

	br_x509_minimal_init(&t->xc, &br_sha256_vtable, s->ta, s->n);
	br_x509_minimal_set_rsa(&t->xc, br_ssl_engine_get_rsavrfy(eng));
	br_x509_minimal_set_ecdsa(&t->xc, br_ssl_engine_get_ec(eng),
		br_ssl_engine_get_ecdsa(eng));
	br_x509_minimal_set_minrsa(&t->xc, 2048 / 8);
	br_x509_minimal_set_time(&t->xc, days, secs);
	for (size_t i = 0; i < sizeof hashes / sizeof *hashes; i++) {
		br_ssl_engine_set_hash(eng, hashes[i].id, hashes[i].hc);
		br_x509_minimal_set_hash(&t->xc, hashes[i].id, hashes[i].hc);
	}
	br_ssl_engine_set_x509(eng, &t->xc.vtable);
	br_ssl_engine_set_buffer(eng, t->buf, sizeof t->buf, 1);
	br_ssl_engine_inject_entropy(eng, seed, seedlen);
	if (!br_ssl_client_reset(&t->cc, host, 0))
		return br_ssl_engine_last_error(eng);
	br_sslio_init(&t->io, eng, rd, ctx, wr, ctx);
	br_sslio_flush(&t->io);
	return br_ssl_engine_last_error(eng);
}

int tls_read(struct tls *t, void *buf, size_t n)
{
	int k = br_sslio_read(&t->io, buf, n);

	if (k < 0 && br_ssl_engine_last_error(&t->cc.eng) == BR_ERR_OK)
		return 0;
	return k;
}

int tls_write(struct tls *t, const void *buf, size_t n)
{
	if (br_sslio_write_all(&t->io, buf, n) < 0)
		return -1;
	return br_sslio_flush(&t->io);
}

int tls_error(struct tls *t)
{
	return br_ssl_engine_last_error(&t->cc.eng);
}
