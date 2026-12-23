#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <dev.h>

#include "font.h"
#include "puzzles.h"

#define STATUS 20
#define WHEEL 0x18

struct blitter {
	int w, h;
	uint32_t *px;
};

struct frontend {
	midend *me;
	uint32_t *px;
	uint64_t surface;
	int w, h;
	int ox, oy, pw, ph;
	int cx0, cy0, cx1, cy1;
	uint32_t *colours;
	char status[128];
	bool timing;
	uint64_t last;
	int button;
};

static frontend fe;

void fatal(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputs("\n", stderr);
	exit(1);
}

void frontend_default_colour(frontend *f, float *output)
{
	(void)f;
	output[0] = output[1] = output[2] = 0.9F;
}

void get_random_seed(void **seed, int *size)
{
	char *b = snewn(16, char);

	if (bunix_readfile("/dev/random", b, 16) != 16)
		snprintf(b, 16, "%lx", (unsigned long)(time(NULL) ^ bunix_millis()));
	*seed = b;
	*size = 16;
}

void activate_timer(frontend *f)
{
	if (!f->timing)
		f->last = bunix_millis();
	f->timing = true;
}

void deactivate_timer(frontend *f)
{
	f->timing = false;
}

static void window_clip(void)
{
	fe.cx0 = fe.cy0 = 0;
	fe.cx1 = fe.w;
	fe.cy1 = fe.h;
}

static void puzzle_clip(drawing *dr, int x, int y, int w, int h)
{
	(void)dr;
	fe.cx0 = max(x, 0) + fe.ox;
	fe.cy0 = max(y, 0) + fe.oy;
	fe.cx1 = min(x + w, fe.pw) + fe.ox;
	fe.cy1 = min(y + h, fe.ph) + fe.oy;
}

static void puzzle_unclip(drawing *dr)
{
	puzzle_clip(dr, 0, 0, fe.pw, fe.ph);
}

static void fill(int x, int y, int w, int h, uint32_t c)
{
	int x1 = min(x + w, fe.cx1), y1 = min(y + h, fe.cy1);

	x = max(x, fe.cx0);
	for (y = max(y, fe.cy0); y < y1; y++)
		for (int i = x; i < x1; i++)
			fe.px[(size_t)y * fe.w + i] = c;
}

static void text_at(int x, int y, int scale, uint32_t c, const char *s)
{
	for (; *s; s++, x += 6 * scale) {
		int ch = *s >= ' ' && *s <= '~' ? *s : '?';

		for (int i = 0; i < 5; i++)
			for (int j = 0; j < 7; j++)
				if (font[ch - ' '][i] >> j & 1)
					fill(x + i * scale, y + j * scale, scale,
						scale, c);
	}
}

static void puzzle_text(drawing *dr, int x, int y, int fonttype, int fontsize,
	int align, int colour, const char *text)
{
	int scale = max((fontsize + 4) / 10, 1);

	(void)dr;
	(void)fonttype;
	if (align & ALIGN_VCENTRE)
		y -= 7 * scale / 2;
	else
		y -= 7 * scale;
	if (align & ALIGN_HCENTRE)
		x -= ((int)strlen(text) * 6 - 1) * scale / 2;
	else if (align & ALIGN_HRIGHT)
		x -= ((int)strlen(text) * 6 - 1) * scale;
	text_at(fe.ox + x, fe.oy + y, scale, fe.colours[colour], text);
}

static void puzzle_rect(drawing *dr, int x, int y, int w, int h, int colour)
{
	(void)dr;
	fill(fe.ox + x, fe.oy + y, w, h, fe.colours[colour]);
}

static void puzzle_line(drawing *dr, int x1, int y1, int x2, int y2, int colour)
{
	int dx = abs(x2 - x1), dy = -abs(y2 - y1);
	int sx = x1 < x2 ? 1 : -1, sy = y1 < y2 ? 1 : -1;
	int err = dx + dy;

	for (;;) {
		puzzle_rect(dr, x1, y1, 1, 1, colour);
		if (x1 == x2 && y1 == y2)
			return;
		int e = 2 * err;
		if (e >= dy) {
			err += dy;
			x1 += sx;
		}
		if (e <= dx) {
			err += dx;
			y1 += sy;
		}
	}
}

static int by_value(const void *a, const void *b)
{
	return *(const int *)a - *(const int *)b;
}

static void puzzle_polygon(drawing *dr, const int *p, int n, int fillcolour,
	int outline)
{
	int top = p[1], bottom = p[1];
	int *cross = snewn(n, int);

	for (int i = 1; i < n; i++) {
		top = min(top, p[2 * i + 1]);
		bottom = max(bottom, p[2 * i + 1]);
	}
	top = max(top, 0);
	bottom = min(bottom, fe.ph);
	for (int y = top; fillcolour >= 0 && y < bottom; y++) {
		int k = 0;

		for (int i = 0; i < n; i++) {
			const int *a = &p[2 * i], *b = &p[2 * ((i + 1) % n)];

			if ((a[1] <= y) != (b[1] <= y))
				cross[k++] = a[0] + (b[0] - a[0])
					* (2 * (y - a[1]) + 1) / (2 * (b[1] - a[1]));
		}
		qsort(cross, k, sizeof(int), by_value);
		for (int i = 0; i + 1 < k; i += 2)
			puzzle_rect(dr, cross[i], y, cross[i + 1] - cross[i] + 1, 1,
				fillcolour);
	}
	sfree(cross);
	for (int i = 0; i < n; i++) {
		int j = (i + 1) % n;

		puzzle_line(dr, p[2 * i], p[2 * i + 1], p[2 * j], p[2 * j + 1],
			outline);
	}
}

static void puzzle_circle(drawing *dr, int cx, int cy, int r, int fillcolour,
	int outline)
{
	for (int y = -r; y <= r; y++)
		for (int x = -r; x <= r; x++) {
			int d = x * x + y * y;

			if (d > r * (r + 1))
				continue;
			if (d > r * (r - 1))
				puzzle_rect(dr, cx + x, cy + y, 1, 1, outline);
			else if (fillcolour >= 0)
				puzzle_rect(dr, cx + x, cy + y, 1, 1, fillcolour);
		}
}

static void puzzle_update(drawing *dr, int x, int y, int w, int h)
{
	(void)dr, (void)x, (void)y, (void)w, (void)h;
}

static void puzzle_start(drawing *dr)
{
	(void)dr;
}

static void puzzle_end(drawing *dr)
{
	(void)dr;
	bunix_flip(fe.surface);
}

static void draw_status(void)
{
	int scale = (int)strlen(fe.status) * 12 + 8 <= fe.w ? 2 : 1;

	window_clip();
	fill(0, fe.h - STATUS, fe.w, STATUS, fe.colours[0]);
	text_at(4, fe.h - STATUS + 3, scale, 0, fe.status);
	puzzle_unclip(NULL);
}

static void puzzle_status(drawing *dr, const char *text)
{
	(void)dr;
	snprintf(fe.status, sizeof fe.status, "%s", text);
	draw_status();
	bunix_flip(fe.surface);
}

static blitter *puzzle_blitter_new(drawing *dr, int w, int h)
{
	blitter *bl = snew(blitter);

	(void)dr;
	bl->w = w;
	bl->h = h;
	bl->px = snewn((size_t)w * h, uint32_t);
	return bl;
}

static void puzzle_blitter_free(drawing *dr, blitter *bl)
{
	(void)dr;
	sfree(bl->px);
	sfree(bl);
}

static bool inside(int x, int y)
{
	return x >= 0 && y >= 0 && x < fe.pw && y < fe.ph;
}

static void puzzle_blitter_save(drawing *dr, blitter *bl, int x, int y)
{
	(void)dr;
	for (int j = 0; j < bl->h; j++)
		for (int i = 0; i < bl->w; i++)
			if (inside(x + i, y + j))
				bl->px[j * bl->w + i] = fe.px[(size_t)(fe.oy + y + j)
					* fe.w + fe.ox + x + i];
}

static void puzzle_blitter_load(drawing *dr, blitter *bl, int x, int y)
{
	(void)dr;
	for (int j = 0; j < bl->h; j++)
		for (int i = 0; i < bl->w; i++)
			if (inside(x + i, y + j))
				fe.px[(size_t)(fe.oy + y + j) * fe.w + fe.ox + x + i]
					= bl->px[j * bl->w + i];
}

static const drawing_api api = {
	.version = 1,
	.draw_text = puzzle_text,
	.draw_rect = puzzle_rect,
	.draw_line = puzzle_line,
	.draw_polygon = puzzle_polygon,
	.draw_circle = puzzle_circle,
	.draw_update = puzzle_update,
	.clip = puzzle_clip,
	.unclip = puzzle_unclip,
	.start_draw = puzzle_start,
	.end_draw = puzzle_end,
	.status_bar = puzzle_status,
	.blitter_new = puzzle_blitter_new,
	.blitter_free = puzzle_blitter_free,
	.blitter_save = puzzle_blitter_save,
	.blitter_load = puzzle_blitter_load,
};

static void layout(int w, int h)
{
	fe.w = w;
	fe.h = h;
	fe.pw = w;
	fe.ph = h - STATUS;
	midend_size(fe.me, &fe.pw, &fe.ph, true, 1.0);
	fe.ox = max((w - fe.pw) / 2, 0);
	fe.oy = max((h - STATUS - fe.ph) / 2, 0);
	fe.pw = min(fe.pw, w);
	fe.ph = min(fe.ph, h - STATUS);
	window_clip();
	fill(0, 0, w, h, fe.colours[0]);
	draw_status();
	midend_force_redraw(fe.me);
}

static void load_colours(void)
{
	int n;
	float *c = midend_colours(fe.me, &n);

	fe.colours = snewn(n, uint32_t);
	for (int i = 0; i < n; i++)
		fe.colours[i] = (uint32_t)(c[3 * i] * 255) << 16
			| (uint32_t)(c[3 * i + 1] * 255) << 8
			| (uint32_t)(c[3 * i + 2] * 255);
	sfree(c);
}

static void send(int x, int y, int button)
{
	if (midend_process_key(fe.me, x, y, button) == PKR_QUIT)
		exit(0);
}

static void mouse(void)
{
	unsigned char ev[8];

	while (bunix_readfile("/dev/winmouse", ev, 8) == 8) {
		int x = (ev[0] | ev[1] << 8) - fe.ox;
		int y = (ev[2] | ev[3] << 8) - fe.oy;
		int now = ev[4];

		if (now & WHEEL)
			continue;
		if (fe.button && now) {
			send(x, y, fe.button - LEFT_BUTTON + LEFT_DRAG);
		} else if (fe.button) {
			send(x, y, fe.button - LEFT_BUTTON + LEFT_RELEASE);
			fe.button = 0;
		} else if (now) {
			fe.button = now & 1 ? LEFT_BUTTON
				: now & 2 ? RIGHT_BUTTON : MIDDLE_BUTTON;
			send(x, y, fe.button);
		}
	}
}

static void keys(void)
{
	static const int arrows[] = {
		CURSOR_UP, CURSOR_DOWN, CURSOR_RIGHT, CURSOR_LEFT
	};
	int c;

	while ((c = bunix_readchr()) != 0) {
		if (c == 27 && bunix_readchr() == '[') {
			c = bunix_readchr();
			if (c < 'A' || c > 'D')
				continue;
			c = arrows[c - 'A'];
		} else if (c == '\n' || c == '\r') {
			c = CURSOR_SELECT;
		} else if (c == ' ') {
			c = CURSOR_SELECT2;
		}
		send(0, 0, c);
	}
}

int main(int argc, char **argv)
{
	uint32_t w, h;
	const char *bad;

	fe.me = midend_new(&fe, &thegame, &api, &fe);
	if (argc > 1 && (bad = midend_game_id(fe.me, argv[1])) != NULL)
		fatal("%s: %s", thegame.name, bad);
	if (bunix_win_map(thegame.name, &w, &h, &fe.px, &fe.surface) != 0)
		fatal("%s: no desktop, start one with wm", thegame.name);
	if (fe.px == NULL)
		fatal("%s: cannot map the window", thegame.name);
	load_colours();
	midend_new_game(fe.me);
	layout(w, h);
	for (;;) {
		if (bunix_win_dims(&w, &h) == 0
				&& ((int)w != fe.w || (int)h != fe.h))
			layout(w, h);
		mouse();
		keys();
		if (fe.timing) {
			uint64_t now = bunix_millis();

			midend_timer(fe.me, (now - fe.last) / 1000.0F);
			fe.last = now;
		}
		bunix_sleep_ms(15, NULL);
	}
}
