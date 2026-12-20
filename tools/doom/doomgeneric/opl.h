//
// Bunix OPL interface, compatible with the Chocolate Doom OPL API used by
// i_oplmusic.c. The hardware backend writes /dev/opl; the software backend
// renders PCM to /dev/audio.
//

#ifndef OPL_OPL_H
#define OPL_OPL_H

typedef void (*opl_callback_t)(void *data);

typedef enum {
    OPL_INIT_NONE,
    OPL_INIT_OPL2,
    OPL_INIT_OPL3,
} opl_init_result_t;

typedef enum {
    OPL_REGISTER_PORT = 0,
    OPL_DATA_PORT = 1,
    OPL_REGISTER_PORT_OPL3 = 2,
} opl_port_t;

typedef enum {
    opl_doom1_1_666,
    opl_doom2_1_666,
    opl_doom_1_9,
} opl_driver_ver_t;

#define OPL_NUM_OPERATORS 21
#define OPL_NUM_VOICES 9

#define OPL_REG_WAVEFORM_ENABLE 0x01
#define OPL_REG_TIMER1 0x02
#define OPL_REG_TIMER2 0x03
#define OPL_REG_TIMER_CTRL 0x04
#define OPL_REG_FM_MODE 0x08
#define OPL_REG_NEW 0x105

#define OPL_REGS_TREMOLO 0x20
#define OPL_REGS_LEVEL 0x40
#define OPL_REGS_ATTACK 0x60
#define OPL_REGS_SUSTAIN 0x80
#define OPL_REGS_WAVEFORM 0xE0

#define OPL_REGS_FREQ_1 0xA0
#define OPL_REGS_FREQ_2 0xB0
#define OPL_REGS_FEEDBACK 0xC0

#define OPL_SECOND ((unsigned long long)1000 * 1000)
#define OPL_MS ((unsigned long long)1000)
#define OPL_US ((unsigned long long)1)

opl_init_result_t OPL_Init(unsigned int port_base);
void OPL_Shutdown(void);
void OPL_SetSampleRate(unsigned int rate);
void OPL_WritePort(opl_port_t port, unsigned int value);
unsigned int OPL_ReadPort(opl_port_t port);
unsigned int OPL_ReadStatus(void);
void OPL_WriteRegister(int reg, int value);
opl_init_result_t OPL_Detect(void);
void OPL_InitRegisters(int opl3);
void OPL_SetCallback(unsigned long long us, opl_callback_t callback,
                     void *data);
void OPL_AdjustCallbacks(float factor);
void OPL_ClearCallbacks(void);
void OPL_Lock(void);
void OPL_Unlock(void);
void OPL_Delay(unsigned long long us);
void OPL_SetPaused(int paused);

// Bunix extensions: call from the game's sound update each frame, and
// force the software backend (e.g. with the -softopl command line flag).
void OPL_Poll(void);
void OPL_MusicBuffer(short *out, int frames);
void OPL_ForceSoftware(void);

#endif
