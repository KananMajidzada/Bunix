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
#include "nuked-opl3/opl3.h"

#define MAX_CALLBACKS 64

typedef struct {
    uint64_t deadline;
    opl_callback_t cb;
    void *data;
    int used;
} opl_slot_t;

static opl_slot_t callbacks[MAX_CALLBACKS];
static unsigned long long last_ms = 0;
// One sample is a million units, one microsecond is OPL_MIX_RATE units.
// Both MIDI delays and PCM buffer boundaries are exact on this clock.
static uint64_t clock_units;
static opl3_chip chip;
static int paused = 0;
static int locked = 0;
static int use_soft = 0;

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
            callbacks[i].deadline = clock_units + us * OPL_MIX_RATE;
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
            callbacks[i].deadline = clock_units +
                (uint64_t)((callbacks[i].deadline - clock_units) / (double)factor);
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

// Process each event at its scheduled time. Its callback may schedule
// another event at the same instant (a chord or an instrument change).
static void advance_to(uint64_t end, short *out)
{
    for (;;) {
        int next = -1;
        uint64_t when = end;
        for (int i = 0; i < MAX_CALLBACKS; ++i) {
            if (callbacks[i].used && callbacks[i].deadline <= when &&
                (next < 0 || callbacks[i].deadline < when)) {
                next = i;
                when = callbacks[i].deadline;
            }
        }
        if (out != NULL) {
            unsigned frames = when / 1000000 - clock_units / 1000000;
            OPL3_GenerateStream(&chip, out, frames);
            out += 2 * frames;
        }
        clock_units = when;
        if (next < 0) return;
        opl_slot_t event = callbacks[next];
        callbacks[next].used = 0;
        event.cb(event.data);
    }
}

void OPL_Poll(void)
{
    if (use_soft) return;
    uint64_t now = bunix_millis();
    uint64_t elapsed = now - last_ms;
    last_ms = now;
    if (!locked && !paused) advance_to(clock_units + elapsed * 1000 * OPL_MIX_RATE, NULL);
}

void OPL_MusicBuffer(short *out, int frames)
{
    if (use_soft && !paused && !locked) {
        advance_to(clock_units + (uint64_t)frames * 1000000, out);
    } else {
        memset(out, 0, (size_t)frames * 2 * sizeof(*out));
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
    if (use_soft) {
        OPL3_WriteRegBuffered(&chip, reg, value);
    } else {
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

void OPL_ForceSoftware(void)
{
    use_soft = 1;
}

opl_init_result_t OPL_Detect(void)
{
    last_ms = bunix_millis();
    OPL_ClearCallbacks();
    paused = 0;
    clock_units = 0;
    if (!use_soft && bunix_opl_present()) {
        use_soft = 0;
        return OPL_INIT_OPL3;
    }
    use_soft = 1;
    OPL3_Reset(&chip, OPL_MIX_RATE);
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
    use_soft = 0;
}

void M_remove(char *name)
{
    (void)bunix_remove(name);
}
