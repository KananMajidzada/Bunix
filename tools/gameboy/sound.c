#include <stdint.h>

#include <dev.h>

#include "sound.h"

#define RATE 44100
#define FRAMES 738

struct voice {
	int on;
	int length;
	int volume;
	int wait;
	uint32_t phase;
};

static struct voice voices[4];
static uint8_t regs[0x30];
static int ready, sweep_wait, sweep_freq;
static uint16_t noise = 0x7FFF;

static int freq_of(int v)
{
	return regs[v * 5 + 3] | (regs[v * 5 + 4] & 7) << 8;
}

static int dac(int v)
{
	return v == 2 ? regs[10] & 0x80 : regs[v * 5 + 2] & 0xF8;
}

static int swept(void)
{
	int by = sweep_freq >> (regs[0] & 7);

	return regs[0] & 8 ? sweep_freq - by : sweep_freq + by;
}

static void trigger(int v)
{
	struct voice *c = &voices[v];

	c->on = dac(v) != 0;
	if (!c->length)
		c->length = v == 2 ? 256 : 64;
	c->volume = regs[v * 5 + 2] >> 4;
	c->wait = regs[v * 5 + 2] & 7;
	if (v == 2)
		c->phase = 0;
	if (v == 3)
		noise = 0x7FFF;
	if (v == 0) {
		sweep_freq = freq_of(0);
		sweep_wait = regs[0] >> 4 & 7;
		if ((regs[0] & 7) && swept() > 2047)
			c->on = 0;
	}
}

void audio_write(uint16_t addr, uint8_t value)
{
	int r = addr - 0xFF10, v = r / 5;

	if (r < 0 || r >= 0x30)
		return;
	if (!(regs[0x16] & 0x80) && r < 0x16)
		return;
	regs[r] = value;
	if (r == 0x16 && !(value & 0x80)) {
		for (int i = 0; i < 0x16; i++)
			regs[i] = 0;
		for (int i = 0; i < 4; i++)
			voices[i].on = 0;
	}
	if (r >= 20)
		return;
	if (r % 5 == 1)
		voices[v].length = v == 2 ? 256 - value : 64 - (value & 63);
	if (r % 5 == 2 || r == 10)
		voices[v].on = voices[v].on && dac(v);
	if (r % 5 == 4 && value & 0x80)
		trigger(v);
}

uint8_t audio_read(uint16_t addr)
{
	static const uint8_t unused[0x17] = {
		0x80, 0x3F, 0x00, 0xFF, 0xBF, 0xFF, 0x3F, 0x00, 0xFF, 0xBF,
		0x7F, 0xFF, 0x9F, 0xFF, 0xBF, 0xFF, 0xFF, 0x00, 0x00, 0xBF,
		0x00, 0x00, 0x70,
	};
	int r = addr - 0xFF10;
	uint8_t on = 0;

	if (r < 0 || r >= 0x30)
		return 0xFF;
	if (r == 0x16)
		for (int i = 0; i < 4; i++)
			on |= (voices[i].on != 0) << i;
	return r >= 0x20 ? regs[r] : r > 0x16 ? 0xFF
		: (r == 0x16 ? regs[r] & 0x80 : regs[r]) | unused[r] | on;
}

static void clock(void)
{
	static int step;

	step = (step + 1) & 7;
	for (int v = 0; v < 4 && step % 2 == 0; v++)
		if (regs[v * 5 + 4] & 0x40 && voices[v].length
				&& --voices[v].length == 0)
			voices[v].on = 0;
	for (int v = 0; v < 4 && step == 7; v++) {
		int r = regs[v * 5 + 2];

		if (v == 2 || !(r & 7) || --voices[v].wait > 0)
			continue;
		voices[v].wait = r & 7;
		if (r & 8 && voices[v].volume < 15)
			voices[v].volume++;
		else if (!(r & 8) && voices[v].volume > 0)
			voices[v].volume--;
	}
	if ((step == 2 || step == 6) && regs[0] & 0x70 && --sweep_wait <= 0) {
		sweep_wait = regs[0] >> 4 & 7;
		if (swept() > 2047) {
			voices[0].on = 0;
		} else if (regs[0] & 7) {
			sweep_freq = swept();
			regs[3] = sweep_freq;
			regs[4] = (regs[4] & ~7) | sweep_freq >> 8;
		}
	}
}

static uint32_t rate_of(int v)
{
	static const int divisors[] = { 8, 16, 32, 48, 64, 80, 96, 112 };
	double hz;

	if (v == 3)
		hz = 4194304.0 / (divisors[regs[18] & 7] << (regs[18] >> 4));
	else
		hz = (v == 2 ? 65536.0 : 131072.0) / (2048 - freq_of(v));
	return (uint32_t)(int64_t)(hz / RATE * (v == 3 ? 1 << 20 : 4294967296.0));
}

static int level(int v, uint32_t rate)
{
	static const uint8_t duty[] = { 0x01, 0x81, 0x87, 0x7E };
	struct voice *c = &voices[v];
	uint32_t at;

	c->phase += rate;
	if (v == 3) {
		for (; c->phase >= 1 << 20; c->phase -= 1 << 20) {
			int bit = (noise ^ noise >> 1) & 1;

			noise = noise >> 1 | bit << 14;
			if (regs[18] & 8)
				noise = (noise & ~0x40) | bit << 6;
		}
		return noise & 1 ? -c->volume : c->volume;
	}
	if (v == 2) {
		int shift = regs[12] >> 5 & 3;

		at = c->phase >> 27;
		at = regs[0x20 + at / 2] >> (at & 1 ? 0 : 4) & 15;
		return shift ? ((int)at * 2 - 15) >> (shift - 1) : 0;
	}
	return duty[regs[v * 5 + 1] >> 6] >> (7 - (c->phase >> 29)) & 1
		? c->volume : -c->volume;
}

void sound_start(void)
{
	ready = bunix_audio_format(RATE, 2, 16) == 0;
	regs[0x14] = 0x77;
	regs[0x15] = 0xF3;
	regs[0x16] = 0x80;
}

void sound_stop(void)
{
	if (ready)
		bunix_audio_stop();
}

void sound_frame(void)
{
	static int16_t out[FRAMES * 2];
	static double means[2];
	static int until;
	uint32_t rates[4];

	for (int i = 0; i < FRAMES; i++) {
		int sides[2] = { 0, 0 };

		if (until-- <= 0) {
			until = RATE / 512;
			clock();
			for (int v = 0; v < 4; v++)
				rates[v] = rate_of(v);
		} else if (i == 0) {
			for (int v = 0; v < 4; v++)
				rates[v] = rate_of(v);
		}
		for (int v = 0; v < 4; v++) {
			int s = voices[v].on ? level(v, rates[v]) : 0;

			sides[0] += regs[0x15] >> (v + 4) & 1 ? s : 0;
			sides[1] += regs[0x15] >> v & 1 ? s : 0;
		}
		for (int k = 0; k < 2; k++) {
			double s = sides[k]
				* ((regs[0x14] >> (k ? 0 : 4) & 7) + 1) * 34;

			means[k] += (s - means[k]) / 512;
			out[i * 2 + k] = (s - means[k]) * 0.8;
		}
	}
	if (ready)
		bunix_audio_write(out, sizeof out);
}
