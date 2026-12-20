//
// Bunix OPL backend for Chocolate Doom's i_oplmusic.c. Register writes go to
// /dev/opl (hardware OPL3 on the SB16). Callbacks are polled once per game
// frame from the music module instead of using a timer thread.
//

#include <string.h>

#include "dev.h"
#include "doomtype.h"
#include "m_misc.h"
#include "opl.h"
#include "bunix_opl_soft.h"

#define MAX_CALLBACKS 64

typedef struct {
    unsigned long long left;
    opl_callback_t cb;
    void *data;
    int used;
} opl_slot_t;

static opl_slot_t callbacks[MAX_CALLBACKS];
static unsigned long long last_ms = 0;
static unsigned long long last_audio_ms = 0;
static unsigned int sample_rate = 44100;
static int paused = 0;
static int locked = 0;
static int use_soft = 0;
static short pcm[2 * 2048];

void OPL_Lock(void)
{
    locked = 1;
}

void OPL_Unlock(void)
{
    locked = 0;
}

void OPL_ClearCallbacks(void)
{
    int i;
    for (i = 0; i < MAX_CALLBACKS; ++i) {
        callbacks[i].used = 0;
    }
}

void OPL_SetCallback(unsigned long long us, opl_callback_t cb, void *data)
{
    int i;
    if (cb == NULL) {
        return;
    }
    for (i = 0; i < MAX_CALLBACKS; ++i) {
        if (!callbacks[i].used) {
            callbacks[i].left = us;
            callbacks[i].cb = cb;
            callbacks[i].data = data;
            callbacks[i].used = 1;
            return;
        }
    }
}

void OPL_AdjustCallbacks(float factor)
{
    int i;
    for (i = 0; i < MAX_CALLBACKS; ++i) {
        if (callbacks[i].used) {
            callbacks[i].left =
                (unsigned long long)((float)callbacks[i].left * factor);
        }
    }
}

void OPL_SetPaused(int value)
{
    paused = value;
}

void OPL_Delay(unsigned long long us)
{
    unsigned long long until = bunix_millis() + us / 1000 + 1;
    while (bunix_millis() < until) {
        /* wait on the clock, not pause */
    }
}

void OPL_Poll(void)
{
    opl_callback_t due[MAX_CALLBACKS];
    void *data[MAX_CALLBACKS];
    unsigned long long now, delta;
    int i, n = 0;

    if (locked) {
        return;
    }
    now = bunix_millis();
    delta = (now - last_ms) * 1000;
    last_ms = now;
    if (paused) {
        return;
    }
    for (i = 0; i < MAX_CALLBACKS; ++i) {
        if (callbacks[i].used && callbacks[i].left <= delta) {
            due[n] = callbacks[i].cb;
            data[n] = callbacks[i].data;
            ++n;
            callbacks[i].used = 0;
        } else if (callbacks[i].used) {
            callbacks[i].left -= delta;
        }
    }
    for (i = 0; i < n; ++i) {
        due[i](data[i]);
    }
    if (use_soft) {
        unsigned long long elapsed = now - last_audio_ms;
        int frames = (int)((elapsed * OPL_SOFT_RATE) / 1000);
        if (frames > 2048) {
            frames = 2048;
        }
        last_audio_ms = now;
        if (frames > 0) {
            OPLSoft_Render(pcm, frames);
            (void)bunix_audio_write(pcm, (size_t)frames * 4);
        }
    }
}

static void write_triple(int bank, int reg, int val)
{
    unsigned char bytes[3];
    bytes[0] = (unsigned char)bank;
    bytes[1] = (unsigned char)reg;
    bytes[2] = (unsigned char)val;
    (void)bunix_opl_write(bytes, sizeof(bytes));
}

void OPL_WriteRegister(int reg, int value)
{
    OPLSoft_WriteRegister(reg, value);
    if (!use_soft) {
        if ((reg & 0x100) != 0) {
            write_triple(1, reg & 0xff, value);
        } else {
            write_triple(0, reg, value);
        }
    }
}

void OPL_WritePort(opl_port_t port, unsigned int value)
{
    (void)port;
    (void)value;
}

unsigned int OPL_ReadPort(opl_port_t port)
{
    (void)port;
    return 0;
}

unsigned int OPL_ReadStatus(void)
{
    return 0;
}

void OPL_SetSampleRate(unsigned int rate)
{
    sample_rate = rate;
}

void OPL_ForceSoftware(void)
{
    use_soft = 1;
}

opl_init_result_t OPL_Detect(void)
{
    last_ms = bunix_millis();
    last_audio_ms = last_ms;
    OPL_ClearCallbacks();
    paused = 0;
    OPLSoft_Init();
    if (!use_soft && bunix_opl_present()) {
        use_soft = 0;
        return OPL_INIT_OPL3;
    }
    use_soft = 1;
    (void)bunix_audio_format(OPL_SOFT_RATE, OPL_SOFT_CHANNELS, 16);
    return OPL_INIT_OPL3;
}

opl_init_result_t OPL_Init(unsigned int port_base)
{
    (void)port_base;
    return OPL_Detect();
}

void OPL_InitRegisters(int opl3)
{
    int reg;
    OPL_WriteRegister(OPL_REG_WAVEFORM_ENABLE, 0x20);
    OPL_WriteRegister(OPL_REG_FM_MODE, 0x00);
    if (opl3) {
        OPL_WriteRegister(OPL_REG_NEW, 0x01);
    }
    for (reg = 0x20; reg <= 0xFF; ++reg) {
        OPL_WriteRegister(reg, 0);
    }
}

void OPL_Shutdown(void)
{
    int i;
    OPL_ClearCallbacks();
    for (i = 0; i < OPL_NUM_VOICES; ++i) {
        OPL_WriteRegister(OPL_REGS_FREQ_2 + i, 0);
        OPL_WriteRegister(OPL_REGS_FREQ_1 + i, 0);
    }
    OPLSoft_Shutdown();
}

void M_remove(char *name)
{
    (void)bunix_remove(name);
}
