#include <stdint.h>

void sound_write(uint16_t addr, uint8_t value);
uint8_t sound_status(void);
void sound_start(void);
void sound_stop(void);
void sound_frame(uint8_t (*peek)(uint16_t addr));
