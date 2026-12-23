#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static unsigned char *arena;
static size_t used, cap;

struct block {
	size_t n;
	size_t pad;
};

void *malloc(size_t n)
{
	struct block *b;

	n = (n + 15) & ~(size_t)15;
	if (n > cap - used || cap - used - n < sizeof *b)
		return NULL;
	b = (struct block *)(arena + used);
	b->n = n;
	used += sizeof *b + n;
	return b + 1;
}

void free(void *p)
{
	struct block *b = (struct block *)p - 1;

	if (p && (unsigned char *)p + b->n == arena + used)
		used = (size_t)((unsigned char *)b - arena);
}

void *realloc(void *p, size_t n)
{
	void *q;

	if (p && ((struct block *)p - 1)->n >= n)
		return p;
	q = malloc(n);
	if (p && q)
		memcpy(q, p, ((struct block *)p - 1)->n);
	return q;
}

#define abs(x) __builtin_abs(x)
#define STBI_ASSERT(x) ((void)0)
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_ONLY_GIF
#define STBI_ONLY_BMP
#define STBI_NO_STDIO
#define STBI_NO_LINEAR
#define STBI_NO_SIMD
#define STBI_NO_THREAD_LOCALS
#define STBI_NO_FAILURE_STRINGS
#define STBI_MAX_DIMENSIONS 8192
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#include <stb_image.h>

static uint32_t average(const unsigned char *px, size_t w, int n,
	size_t x0, size_t x1, size_t y0, size_t y1)
{
	uint64_t sum[3] = {0, 0, 0};
	uint64_t count = (uint64_t)(x1 - x0) * (y1 - y0);

	for (size_t y = y0; y < y1; y++) {
		const unsigned char *p = px + (y * w + x0) * n;
		for (size_t x = x0; x < x1; x++, p += n) {
			unsigned a = n == 2 ? p[1] : n == 4 ? p[3] : 255;
			for (int i = 0; i < 3; i++)
				sum[i] += p[n > 2 ? i : 0] * a + 255 * (255 - a);
		}
	}
	for (int i = 0; i < 3; i++)
		sum[i] = (sum[i] / count + 127) / 255;
	return (uint32_t)(sum[0] << 16 | sum[1] << 8 | sum[2]);
}

static void fit(size_t w, size_t h, size_t max, size_t *ow, size_t *oh)
{
	size_t dw = *ow, dh = *oh;

	if (dw == 0)
		dw = dh ? w * dh / h : w;
	if (dh == 0)
		dh = h * dw / w;
	if (dw > max) {
		dh = dh * max / dw;
		dw = max;
	}
	*ow = dw ? dw : 1;
	*oh = dh ? dh : 1;
}

int image_load(const unsigned char *src, size_t len, void *mem, size_t memsz,
	uint32_t *out, size_t room, size_t max, size_t *ow, size_t *oh)
{
	int iw, ih, n;
	unsigned char *px;

	arena = mem;
	cap = memsz;
	used = 0;
	px = stbi_load_from_memory(src, (int)len, &iw, &ih, &n, 0);
	if (!px)
		return 0;
	size_t w = (size_t)iw, h = (size_t)ih;
	fit(w, h, max, ow, oh);
	if (*oh > room / *ow)
		return 0;
	for (size_t y = 0; y < *oh; y++) {
		size_t y0 = y * h / *oh, y1 = (y + 1) * h / *oh;
		for (size_t x = 0; x < *ow; x++) {
			size_t x0 = x * w / *ow, x1 = (x + 1) * w / *ow;
			*out++ = average(px, w, n, x0, x1 > x0 ? x1 : x0 + 1,
				y0, y1 > y0 ? y1 : y0 + 1);
		}
	}
	return 1;
}
