#include <stdint.h>

#include <dev.h>

#include "sound.h"

#define RATE 44100
#define FRAMES 735
#define CLOCK 1789773.0

struct voice {
	int length;
	int decay;
	int wait;
	int restart;
	double phase;
};

static struct voice voices[4];
static uint8_t regs[0x18];
static int ready, linear, reload, sweep_wait[2];
static uint16_t noise = 1;

static struct {
	uint16_t at;
	int left;
	int bits;
	uint8_t shift;
	int level;
	double phase;
} pcm;

static int timer(int v)
{
	return regs[v * 4 + 2] | (regs[v * 4 + 3] & 7) << 8;
}

static int swept(int v)
{
	int t = timer(v), r = regs[v * 4 + 1], by = t >> (r & 7);

	return r & 8 ? t - by - (v == 0) : t + by;
}

static void restart_pcm(void)
{
	pcm.at = 0xC000 + regs[0x12] * 64;
	pcm.left = regs[0x13] * 16 + 1;
}

void sound_write(uint16_t addr, uint8_t value)
{
	static const uint8_t lengths[] = {
		10, 254, 20, 2, 40, 4, 80, 6, 160, 8, 60, 10, 14, 12, 26, 14,
		12, 16, 24, 18, 48, 20, 96, 22, 192, 24, 72, 26, 16, 28, 32, 30,
	};
	int r = addr - 0x4000, v = r / 4;

	if (r < 0 || r >= 0x18)
		return;
	regs[r] = value;
	if (r == 0x11)
		pcm.level = value & 0x7F;
	if (r == 0x15) {
		for (int i = 0; i < 4; i++)
			if (!(value >> i & 1))
				voices[i].length = 0;
		if (!(value & 0x10))
			pcm.left = 0;
		else if (!pcm.left)
			restart_pcm();
	}
	if (r >= 0x10 || r % 4 != 3)
		return;
	if (regs[0x15] >> v & 1)
		voices[v].length = lengths[value >> 3];
	voices[v].restart = 1;
	if (v == 2)
		reload = 1;
	else if (v < 2)
		voices[v].phase = 0;
}

uint8_t sound_status(void)
{
	uint8_t on = (pcm.left > 0) << 4;

	for (int i = 0; i < 4; i++)
		on |= (voices[i].length > 0) << i;
	return on;
}

static void clock(void)
{
	static int step;

	for (int v = 0; v < 4; v++) {
		struct voice *c = &voices[v];

		if (v == 2)
			continue;
		if (c->restart) {
			c->restart = 0;
			c->decay = 15;
			c->wait = regs[v * 4] & 15;
		} else if (c->wait-- <= 0) {
			c->wait = regs[v * 4] & 15;
			if (c->decay > 0)
				c->decay--;
			else if (regs[v * 4] & 0x20)
				c->decay = 15;
		}
	}
	if (reload)
		linear = regs[8] & 0x7F;
	else if (linear > 0)
		linear--;
	if (!(regs[8] & 0x80))
		reload = 0;
	step ^= 1;
	if (step)
		return;
	for (int v = 0; v < 4; v++)
		if (voices[v].length > 0
				&& !(regs[v * 4] & (v == 2 ? 0x80 : 0x20)))
			voices[v].length--;
	for (int v = 0; v < 2; v++) {
		int r = regs[v * 4 + 1], t = swept(v);

		if (sweep_wait[v]-- > 0)
			continue;
		sweep_wait[v] = r >> 4 & 7;
		if (!(r & 0x80) || !(r & 7) || timer(v) < 8 || t > 0x7FF || t < 0)
			continue;
		regs[v * 4 + 2] = t;
		regs[v * 4 + 3] = (regs[v * 4 + 3] & ~7) | t >> 8;
	}
}

static int loudness(int v)
{
	return regs[v * 4] & 0x10 ? regs[v * 4] & 15 : voices[v].decay;
}

static double turn(double *phase, double hz)
{
	*phase += hz / RATE;
	if (*phase >= 1)
		*phase -= (int)*phase;
	return *phase;
}

static int pulse(int v)
{
	static const double duty[] = { 0.125, 0.25, 0.5, 0.75 };
	int t = timer(v);

	if (!voices[v].length || t < 8
			|| (!(regs[v * 4 + 1] & 8) && swept(v) > 0x7FF))
		return 0;
	return turn(&voices[v].phase, CLOCK / 16 / (t + 1))
		< duty[regs[v * 4] >> 6] ? loudness(v) : 0;
}

static int triangle(void)
{
	int at = voices[2].phase * 32;

	if (voices[2].length && linear && timer(2) > 1)
		at = turn(&voices[2].phase, CLOCK / 32 / (timer(2) + 1)) * 32;
	return at < 16 ? 15 - at : at - 16;
}

static int hiss(void)
{
	static const int periods[] = { 4, 8, 16, 32, 64, 96, 128, 160, 202, 254,
		380, 508, 762, 1016, 2034, 4068 };
	int tap = regs[14] & 0x80 ? 6 : 1;

	voices[3].phase += CLOCK / periods[regs[14] & 15] / RATE;
	for (; voices[3].phase >= 1; voices[3].phase--)
		noise = noise >> 1 | ((noise ^ noise >> tap) & 1) << 14;
	return voices[3].length && !(noise & 1) ? loudness(3) : 0;
}

static int recorded(uint8_t (*peek)(uint16_t addr))
{
	static const int periods[] = { 428, 380, 340, 320, 286, 254, 226, 214,
		190, 160, 142, 128, 106, 84, 72, 54 };

	pcm.phase += CLOCK / periods[regs[16] & 15] / RATE;
	for (; pcm.phase >= 1; pcm.phase--) {
		if (!pcm.bits) {
			if (!pcm.left && regs[16] & 0x40 && regs[0x15] & 0x10)
				restart_pcm();
			if (!pcm.left)
				continue;
			pcm.shift = peek(pcm.at);
			pcm.at = pcm.at == 0xFFFF ? 0x8000 : pcm.at + 1;
			pcm.left--;
			pcm.bits = 8;
		}
		if (pcm.shift & 1 && pcm.level <= 125)
			pcm.level += 2;
		else if (!(pcm.shift & 1) && pcm.level >= 2)
			pcm.level -= 2;
		pcm.shift >>= 1;
		pcm.bits--;
	}
	return pcm.level;
}

void sound_start(void)
{
	ready = bunix_audio_format(RATE, 1, 16) == 0;
}

void sound_stop(void)
{
	if (ready)
		bunix_audio_stop();
}

void sound_frame(uint8_t (*peek)(uint16_t addr))
{
	static int16_t out[FRAMES];
	static double mean;
	static int until;

	for (int i = 0; i < FRAMES; i++) {
		double s;

		if (until-- <= 0) {
			until = RATE / 240;
			clock();
		}
		s = 0.00752 * (pulse(0) + pulse(1)) + 0.00851 * triangle()
			+ 0.00494 * hiss() + 0.00335 * recorded(peek);
		mean += (s - mean) / 1024;
		out[i] = (s - mean) * 24000;
	}
	if (ready)
		bunix_audio_write(out, sizeof out);
}
