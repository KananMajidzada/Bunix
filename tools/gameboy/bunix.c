#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <dev.h>

#include "sound.h"
#define ENABLE_SOUND 1
#include "peanut_gb.h"

#define ROM "/mnt/apps/gameboy/tobu.gb"

static struct gb_s gb;
static uint8_t *rom, *ram;
static size_t romsize, ramsize;
static uint8_t frame[LCD_HEIGHT][LCD_WIDTH];
static char savepath[256];

static uint8_t rom_read(struct gb_s *g, const uint_fast32_t addr)
{
	(void)g;
	return addr < romsize ? rom[addr] : 0xFF;
}

static uint8_t ram_read(struct gb_s *g, const uint_fast32_t addr)
{
	(void)g;
	return addr < ramsize ? ram[addr] : 0xFF;
}

static void ram_write(struct gb_s *g, const uint_fast32_t addr, const uint8_t v)
{
	(void)g;
	if (addr < ramsize)
		ram[addr] = v;
}

static void failed(struct gb_s *g, const enum gb_error_e error,
	const uint16_t addr)
{
	(void)g;
	fprintf(stderr, "gameboy: error %d at %04x\n", error, addr);
	exit(1);
}

static void draw_line(struct gb_s *g, const uint8_t *px, const uint_fast8_t y)
{
	(void)g;
	memcpy(frame[y], px, LCD_WIDTH);
}

static uint8_t *load(const char *path, size_t *size)
{
	FILE *f = fopen(path, "rb");
	uint8_t *p;

	if (!f)
		return NULL;
	fseek(f, 0, SEEK_END);
	*size = ftell(f);
	fseek(f, 0, SEEK_SET);
	p = malloc(*size);
	if (p && fread(p, 1, *size, f) != *size)
		p = NULL;
	fclose(f);
	return p;
}

static void save(void)
{
	if (ramsize && bunix_writefile(savepath, ram, ramsize) != (ssize_t)ramsize)
		fprintf(stderr, "gameboy: cannot write %s\n", savepath);
}

static int button(int code)
{
	switch (code) {
	case 0x2D: return JOYPAD_A;
	case 0x2C: return JOYPAD_B;
	case 0x0E: return JOYPAD_SELECT;
	case 0x1C: return JOYPAD_START;
	case 0x4D: return JOYPAD_RIGHT;
	case 0x4B: return JOYPAD_LEFT;
	case 0x48: return JOYPAD_UP;
	case 0x50: return JOYPAD_DOWN;
	}
	return 0;
}

static void keys(void)
{
	uint64_t ev;

	while (bunix_kbd_event(&ev)) {
		int code = ev & 0x7F;

		if (code == 0x01)
			exit(0);
		if (ev & BUNIX_KEY_UP)
			gb.direct.joypad |= button(code);
		else
			gb.direct.joypad &= ~button(code);
	}
}

static void draw(uint32_t *px, uint32_t w, uint32_t h)
{
	static const uint32_t shades[] = { 0xE0F8D0, 0x88C070, 0x346856, 0x081820 };
	uint32_t s = w / LCD_WIDTH < h / LCD_HEIGHT ? w / LCD_WIDTH : h / LCD_HEIGHT;

	if (s == 0)
		s = 1;
	uint32_t pw = LCD_WIDTH * s, ph = LCD_HEIGHT * s;
	uint32_t ox = w > pw ? (w - pw) / 2 : 0, oy = h > ph ? (h - ph) / 2 : 0;

	for (uint32_t y = 0; y < h; y++)
		for (uint32_t x = 0; x < w; x++)
			px[(size_t)y * w + x] = x >= ox && y >= oy && x - ox < pw
				&& y - oy < ph
				? shades[frame[(y - oy) / s][(x - ox) / s] & 3] : 0;
}

int main(int argc, char **argv)
{
	const char *path = argc > 1 ? argv[1] : ROM;
	uint32_t w, h, *px;
	uint64_t surface;

	if (!(rom = load(path, &romsize)) || romsize < 0x8000) {
		fprintf(stderr, "gameboy: cannot read %s\n", path);
		return 1;
	}
	if (gb_init(&gb, rom_read, ram_read, ram_write, failed, NULL)
			!= GB_INIT_NO_ERROR) {
		fprintf(stderr, "gameboy: %s is not a Game Boy game it can play\n",
			path);
		return 1;
	}
	snprintf(savepath, sizeof savepath, "%s.sav", path);
	gb_get_save_size_s(&gb, &ramsize);
	if (ramsize) {
		size_t had = 0;
		uint8_t *old = load(savepath, &had);

		ram = calloc(1, ramsize);
		if (!ram)
			return 1;
		if (old && had == ramsize)
			memcpy(ram, old, ramsize);
	}
	if (bunix_win_map("gameboy", &w, &h, &px, &surface) != 0 || !px) {
		fprintf(stderr, "gameboy: no desktop, start one with wm\n");
		return 1;
	}
	atexit(save);
	atexit(sound_stop);
	sound_start();
	gb_init_lcd(&gb, draw_line);

	uint64_t start = bunix_millis();
	for (uint64_t n = 1;; n++) {
		uint64_t due = start + n * 1000 * SCREEN_REFRESH_CYCLES / DMG_CLOCK_FREQ_INT;
		uint64_t now;

		keys();
		gb_run_frame(&gb);
		sound_frame();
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
