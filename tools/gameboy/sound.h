#include <stdint.h>

void audio_write(uint16_t addr, uint8_t value);
uint8_t audio_read(uint16_t addr);
void sound_start(void);
void sound_stop(void);
void sound_frame(void);
