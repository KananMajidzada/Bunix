// tone - set the format, then play a second of 440 Hz through /dev/audio.

#include <stdint.h>
#include <stdio.h>

#include <dev.h>

// One 64-step sine cycle.
static const int16_t sine[64] = {
    0, 1960, 3902, 5806, 7654, 9428, 11111, 12688,
    14142, 15460, 16629, 17638, 18478, 19139, 19616, 19904,
    20000, 19904, 19616, 19139, 18478, 17638, 16629, 15460,
    14142, 12688, 11111, 9428, 7654, 5806, 3902, 1960,
    0, -1960, -3902, -5806, -7654, -9428, -11111, -12688,
    -14142, -15460, -16629, -17638, -18478, -19139, -19616, -19904,
    -20000, -19904, -19616, -19139, -18478, -17638, -16629, -15460,
    -14142, -12688, -11111, -9428, -7654, -5806, -3902, -1960,
};

#define RATE 44100
#define HZ 440

int main(void) {
    if (bunix_audio_format(RATE, 1, 16) != 0) {
        printf("tone: this machine has no sound card\n");
        return 1;
    }

    // Fixed-point phase keeps the pitch from drifting.
    const uint32_t step = (uint32_t)(((uint64_t)64 * HZ * 65536) / RATE);
    uint32_t phase = 0;

    int16_t buf[1024];
    const uint32_t total = RATE;  // one second
    for (uint32_t done = 0; done < total; done += 1024) {
        uint32_t n = total - done;
        if (n > 1024) n = 1024;
        for (uint32_t i = 0; i < n; i++) {
            buf[i] = sine[(phase >> 16) & 63];
            phase += step;
        }
        bunix_audio_write(buf, (size_t)n * sizeof(int16_t));
    }

    // Let the last block finish before exit stops the sound.
    bunix_sleepms(500);
    bunix_audio_stop();
    printf("tone: played %d Hz for a second\n", HZ);
    return 0;
}
