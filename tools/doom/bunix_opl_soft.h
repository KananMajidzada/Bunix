//
// Software OPL3 fallback: consumes OPL register writes and renders PCM.
// Used when no hardware OPL3 is available (or when forced for testing).
//

#ifndef BUNIX_OPL_SOFT_H
#define BUNIX_OPL_SOFT_H

#define OPL_SOFT_RATE 44100
#define OPL_SOFT_CHANNELS 2

void OPLSoft_Init(void);
void OPLSoft_WriteRegister(int reg, int value);
// Renders 'frames' stereo 16-bit frames into out (2 * frames shorts).
void OPLSoft_Render(short *out, int frames);
void OPLSoft_Shutdown(void);

#endif
