#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <dev.h>

#include "agnes.h"
#include "sound.h"

#define ROM "/mnt/apps/nes/falling.nes"

static agnes_t *nes;
static agnes_input_t pad;

static uint8_t peek(uint16_t addr)
{
	return agnes_peek(nes, addr);
}

static bool *button(int code)
{
	switch (code) {
	case 0x2D: return &pad.a;
	case 0x2C: return &pad.b;
	case 0x0E: return &pad.select;
	case 0x1C: return &pad.start;
	case 0x4D: return &pad.right;
	case 0x4B: return &pad.left;
	case 0x48: return &pad.up;
	case 0x50: return &pad.down;
	}
	return NULL;
}

static void keys(void)
{
	uint64_t ev;

	while (bunix_kbd_event(&ev)) {
		bool *b = button(ev & 0x7F);

		if ((ev & 0x7F) == 0x01)
			exit(0);
		if (b)
			*b = !(ev & BUNIX_KEY_UP);
	}
}

static void draw(uint32_t *px, uint32_t w, uint32_t h)
{
	static uint32_t line[AGNES_SCREEN_WIDTH];
	uint32_t sx = w / AGNES_SCREEN_WIDTH, sy = h / AGNES_SCREEN_HEIGHT;
	uint32_t s = sx < sy ? sx : sy;

	if (s == 0)
		s = 1;
	uint32_t pw = AGNES_SCREEN_WIDTH * s, ph = AGNES_SCREEN_HEIGHT * s;
	uint32_t ox = w > pw ? (w - pw) / 2 : 0, oy = h > ph ? (h - ph) / 2 : 0;

	memset(px, 0, (size_t)w * h * 4);
	for (uint32_t y = 0; y < ph && y + oy < h; y++) {
		uint32_t *to = px + (size_t)(y + oy) * w + ox;

		if (y % s == 0) {
			for (int x = 0; x < AGNES_SCREEN_WIDTH; x++) {
				agnes_color_t c = agnes_get_screen_pixel(nes, x, y / s);
				line[x] = c.r << 16 | c.g << 8 | c.b;
			}
		}
		for (uint32_t x = 0; x < pw && x + ox < w; x++)
			to[x] = line[x / s];
	}
}

int main(int argc, char **argv)
{
	uint32_t w, h, *px;
	uint64_t surface, start;
	const char *path = argc > 1 ? argv[1] : ROM;
	struct bunix_stat st;
	void *rom;

	if (!bunix_stat(path, &st) || st.mode || !(rom = malloc(st.size))
			|| bunix_readfile(path, rom, st.size) != (ssize_t)st.size) {
		fprintf(stderr, "nes: cannot read %s\n", path);
		return 1;
	}
	nes = agnes_make();
	if (!nes || !agnes_load_ines_data(nes, rom, st.size)) {
		fprintf(stderr, "nes: %s is not a NES game it can play\n", path);
		return 1;
	}
	if (bunix_win_map("nes", &w, &h, &px, &surface) != 0 || !px) {
		fprintf(stderr, "nes: no desktop, start one with wm\n");
		return 1;
	}
	atexit(sound_stop);
	sound_start();
	start = bunix_millis();
	for (uint64_t n = 1;; n++) {
		uint64_t due = start + n * 1000 / 60, now;

		keys();
		agnes_set_input(nes, &pad, NULL);
		if (!agnes_next_frame(nes)) {
			fprintf(stderr, "nes: the game stopped\n");
			return 1;
		}
		sound_frame(peek);
		now = bunix_millis();
		if (now < due || n % 8 == 0) {
			bunix_win_dims(&w, &h);
			draw(px, w, h);
			bunix_flip(surface);
			now = bunix_millis();
		}
		if (now < due) {
			bunix_sleep_ms(due - now, NULL);
		} else if (now > due + 200) {
			start = now;
			n = 0;
		}
	}
}
