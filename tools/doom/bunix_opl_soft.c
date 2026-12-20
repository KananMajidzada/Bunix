//
// A small software OPL2/3-style FM synthesizer. It keeps the same register
// map as the hardware chip so the DOOM music sequencer can drive either
// backend. The sound is intentionally simple: four waveforms, per-operator
// ADSR, two-operator FM with feedback, and stereo mix. Enough for the WAD's
// music to be heard on machines with no OPL chip.
//

#include <string.h>

#include "bunix_opl_soft.h"

static unsigned char regs[256];
static unsigned char opoff[18];
static unsigned int phase[18];
static unsigned long long step[18];
static unsigned char est[18];
static unsigned int env[18];
static int keydown[9];
static int lastout[9];
static short sine[256];
static int ready = 0;

static const unsigned char voice_ops[2][9] = {
    { 0x00, 0x01, 0x02, 0x08, 0x09, 0x0a, 0x10, 0x11, 0x12 },
    { 0x03, 0x04, 0x05, 0x0b, 0x0c, 0x0d, 0x13, 0x14, 0x15 },
};

static void init_sine(void)
{
    int i;
    sine[0] = 0;
    sine[1] = 803; // sin(2*pi/256) * 32768
    for (i = 2; i < 256; ++i) {
        sine[i] = (short)(((131053LL * sine[i - 1]) >> 16) - sine[i - 2]);
    }
}

void OPLSoft_Init(void)
{
    int ch, w;
    memset(regs, 0, sizeof(regs));
    memset(phase, 0, sizeof(phase));
    memset(step, 0, sizeof(step));
    memset(est, 0, sizeof(est));
    memset(env, 0, sizeof(env));
    memset(keydown, 0, sizeof(keydown));
    memset(lastout, 0, sizeof(lastout));
    for (ch = 0; ch < 9; ++ch) {
        for (w = 0; w < 2; ++w) {
            opoff[ch + w * 9] = voice_ops[w][ch];
        }
    }
    init_sine();
    ready = 1;
}

void OPLSoft_Shutdown(void)
{
    int ch;
    for (ch = 0; ch < 9; ++ch) {
        regs[0xB0 + ch] &= 0xDF;
    }
}

void OPLSoft_WriteRegister(int reg, int value)
{
    if (!ready) {
        OPLSoft_Init();
    }
    if ((reg & 0x100) != 0) {
        reg &= 0xff;
    };
    if (reg < 0x100) {
        regs[reg] = (unsigned char)value;
    }
}

static void advance_env(int op)
{
    int off = opoff[op];
    int ch = op % 9;
    int on = (regs[0xB0 + ch] & 0x20) != 0;
    int sustain = 1023 >> ((regs[0x80 + off] >> 4) & 0x0f);

    if (on && est[op] == 0) {
        est[op] = 1;
        env[op] = 0;
    } else if (!on && est[op] != 0) {
        est[op] = 4;
    }
    switch (est[op]) {
    case 1:
        env[op] += ((regs[0x60 + off] >> 4) & 0x0f) * 4 + 4;
        if (env[op] >= 1023) {
            env[op] = 1023;
            est[op] = 2;
        }
        break;
    case 2:
        env[op] -= ((regs[0x60 + off] & 0x0f) + 1) * 2;
        if ((int)env[op] <= sustain) {
            env[op] = (unsigned int)sustain;
            est[op] = 3;
        }
        break;
    case 4:
        env[op] -= ((regs[0x80 + off] & 0x0f) + 1) * 2;
        if ((int)env[op] <= 0) {
            env[op] = 0;
            est[op] = 0;
        }
        break;
    default:
        break;
    }
}

static int eval_op(int op, int shift)
{
    int off = opoff[op];
    unsigned int ph = phase[op] + (unsigned int)shift;
    int v = sine[(ph >> 24) & 0xff];
    int vol = 63 - (regs[0x40 + off] & 0x3f);

    switch (regs[0xE0 + off] & 3) {
    case 1:
        if (v < 0) {
            v = 0;
        }
        break;
    case 2:
        if (v < 0) {
            v = -v;
        }
        break;
    case 3:
        v = v < 0 ? -12000 : 12000;
        break;
    default:
        break;
    }
    return (v * vol * (int)env[op]) / (63 * 1023);
}

void OPLSoft_Render(short *out, int frames)
{
    int ch, w, f;

    if (!ready) {
        OPLSoft_Init();
    }
    for (ch = 0; ch < 9; ++ch) {
        unsigned int fnum = regs[0xA0 + ch] |
            ((unsigned int)(regs[0xB0 + ch] & 3) << 8);
        int block = (regs[0xB0 + ch] >> 2) & 7;
        unsigned long long hz =
            ((unsigned long long)fnum * 49716ULL) >> (20 - block);
        if (hz > OPL_SOFT_RATE / 2) {
            hz = OPL_SOFT_RATE / 2;
        }
        for (w = 0; w < 2; ++w) {
            int op = ch + w * 9;
            step[op] = hz * (1ULL << 32) / OPL_SOFT_RATE;
        }
    }
    for (f = 0; f < frames; ++f) {
        int mix = 0;
        for (ch = 0; ch < 9; ++ch) {
            int fb = (regs[0xC0 + ch] >> 1) & 7;
            int additive = regs[0xC0 + ch] & 1;
            int fbshift = 8 - fb;
            int fbval;
            int mod, car;
            int op;

            for (w = 0; w < 2; ++w) {
                advance_env(ch + w * 9);
            }
            mod = eval_op(ch, 0);
            fbval = ((mod + lastout[ch]) * (1 << fbshift)) / 2;
            car = eval_op(ch + 9, additive ? 0 : fbval * 16);
            mix += car + (additive ? mod : 0);
            lastout[ch] = mod;
            for (w = 0; w < 2; ++w) {
                op = ch + w * 9;
                phase[op] += (unsigned int)step[op];
            }
        }
        mix /= 4;
        if (mix > 32767) {
            mix = 32767;
        }
        if (mix < -32768) {
            mix = -32768;
        }
        out[f * 2] = (short)mix;
        out[f * 2 + 1] = (short)mix;
    }
}
