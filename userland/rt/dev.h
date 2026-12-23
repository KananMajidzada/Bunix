// dev.h - /dev/fb, /dev/kbd, /dev/mouse helpers for drawing programs.

#ifndef BUNIX_DEV_H
#define BUNIX_DEV_H

#include <stddef.h>
#include <stdint.h>
#include "syscalls.h"

#define BUNIX_KEY_UP  0x100
#define BUNIX_KEY_EXT 0x200

static inline int bunix_mouse_event(uint64_t *ev) {
    return bunix_readfile("/dev/mouse", ev, sizeof(*ev)) == (ssize_t)sizeof(*ev);
}

static inline void bunix_win_grab(int on) {
    bunix_writefile("/dev/wingrab", on ? "1" : "0", 1);
}

static inline int bunix_win_dims(uint32_t *w, uint32_t *h) {
    char buf[32];
    ssize_t n = bunix_readfile("/dev/win", buf, sizeof(buf) - 1);
    if (n <= 0) return -1;
    buf[n] = 0;
    uint32_t a = 0, b = 0;
    const char *p = buf;
    while (*p >= '0' && *p <= '9') a = a * 10 + (uint32_t)(*p++ - '0');
    while (*p == ' ') p++;
    while (*p >= '0' && *p <= '9') b = b * 10 + (uint32_t)(*p++ - '0');
    if (a == 0 || b == 0) return -1;
    *w = a;
    *h = b;
    return 0;
}

static inline int bunix_win_open(const char *name, uint32_t *w, uint32_t *h) {
    if (bunix_writeat("/dev/win", 0, name, path_len(name)) <= 0) return -1;
    return bunix_win_dims(w, h);
}

static inline uint64_t bunix_win_surface(void) {
    char buf[32];
    ssize_t n = bunix_readfile("/dev/win", buf, sizeof(buf) - 1);
    if (n <= 0) return 0;
    buf[n] = 0;
    const char *p = buf;
    uint64_t a = 0, b = 0, c = 0;
    while (*p >= '0' && *p <= '9') a = a * 10 + (uint64_t)(*p++ - '0');
    while (*p == ' ') p++;
    while (*p >= '0' && *p <= '9') b = b * 10 + (uint64_t)(*p++ - '0');
    while (*p == ' ') p++;
    while (*p >= '0' && *p <= '9') c = c * 10 + (uint64_t)(*p++ - '0');
    return b == 0 ? 0 : c;
}

static inline void bunix_flip(uint64_t surface) {
    uint64_t id = surface;
    bunix_writeat("/dev/flip", 0, &id, sizeof(id));
}

static inline int bunix_win_map(const char *name, uint32_t *w, uint32_t *h,
        uint32_t **pixels, uint64_t *surface) {
    *pixels = 0;
    *surface = 0;
    if (bunix_win_open(name, w, h) != 0) return -1;
    *surface = bunix_win_surface();
    if (*surface != 0) *pixels = bunix_surface_map(*surface);
    return 0;
}

static inline int bunix_fb_dims(uint32_t *w, uint32_t *h) {
    char buf[32];
    ssize_t n = bunix_readfile("/proc/fb", buf, sizeof(buf) - 1);
    if (n <= 0) return -1;
    buf[n] = 0;
    uint32_t a = 0, b = 0;
    const char *p = buf;
    while (*p >= '0' && *p <= '9') a = a * 10 + (uint32_t)(*p++ - '0');
    while (*p == ' ') p++;
    while (*p >= '0' && *p <= '9') b = b * 10 + (uint32_t)(*p++ - '0');
    if (a == 0 || b == 0) return -1;
    *w = a;
    *h = b;
    return 0;
}

// Draws pixels: off is a byte offset into the screen's file, so writing at 0
// is a whole frame and writing at row*stride is the band below it. What is
// written shows once the call returns; a frame is never seen half-painted.
static inline ssize_t bunix_fb_write(uint64_t off, const void *px, size_t bytes) {
    return bunix_writeat("/dev/fb", off, px, bytes);
}

// Takes pixels back off the screen, packed the same way. A program that wants
// to put the screen back as it found it saves it first with this.
static inline ssize_t bunix_fb_read(uint64_t off, void *px, size_t bytes) {
    return bunix_readat("/dev/fb", off, px, bytes);
}

static inline int bunix_kbd_event(uint64_t *ev) {
    return bunix_readfile("/dev/kbd", ev, sizeof(*ev)) == (ssize_t)sizeof(*ev);
}

// Milliseconds since boot. /proc/millis shows the same number as a file,
// but reading and parsing that text on every loop made sound-heavy programs
// spend more time asking the time than drawing their next frame.
static inline uint64_t bunix_millis(void) {
    return syscall0(SYS_MILLIS);
}

// Waits for ms to pass, giving the processor to other programs meanwhile.
// There is no sleep system call; the clock file is read again and again until
// the time is up, yielding between reads.
static inline void bunix_sleepms(uint64_t ms) {
    uint64_t until = bunix_millis() + ms;
    while (bunix_millis() < until) {
        bunix_yield();
    }
}

// /dev/audio PCM, /dev/audioctl format/stop/volume.

static inline int bunix_audio_putnum(char *buf, int n, uint32_t v) {
    char tmp[10];
    int k = 0;
    if (v == 0) {
        buf[n++] = '0';
        return n;
    }
    while (v > 0) {
        tmp[k++] = (char)('0' + (v % 10));
        v /= 10;
    }
    while (k > 0) {
        buf[n++] = tmp[--k];
    }
    return n;
}

// Sets the format of /dev/audio. Returns 0 on success.
static inline int bunix_audio_format(uint32_t rate, uint32_t channels,
                                     uint32_t bits) {
    char buf[32];
    int n = bunix_audio_putnum(buf, 0, rate);
    buf[n++] = ' ';
    n = bunix_audio_putnum(buf, n, channels);
    buf[n++] = ' ';
    n = bunix_audio_putnum(buf, n, bits);
    return bunix_writefile("/dev/audioctl", buf, (size_t)n) == n ? 0 : -1;
}

static inline ssize_t bunix_audio_write(const void *pcm, size_t bytes) {
    return bunix_writefile("/dev/audio", pcm, bytes);
}

static inline int bunix_audio_stop(void) {
    return bunix_writefile("/dev/audioctl", "stop", 4) == 4 ? 0 : -1;
}

static inline int bunix_audio_volume(int percent) {
    char buf[16];
    const char *p = "volume ";
    int n = 0;
    while (*p) {
        buf[n++] = *p++;
    };
    n = bunix_audio_putnum(buf, n, (uint32_t)percent);
    return bunix_writefile("/dev/audioctl", buf, (size_t)n) == n ? 0 : -1;
}

// Writes OPL3 registers as (bank, register, value) triples. Bank 0 is the
// first register set, bank 1 the OPL3 extended set.
static inline ssize_t bunix_opl_write(const unsigned char *triples, size_t n) {
    return bunix_writefile("/dev/opl", triples, n);
}

// Nonzero when a hardware OPL3 is available.
static inline int bunix_opl_present(void) {
    char buf[8];
    ssize_t n = bunix_readfile("/dev/opl", buf, sizeof(buf));
    return n > 0 && buf[0] == '1';
}

#endif
