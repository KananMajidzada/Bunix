// syscalls.h - native Bunix syscall wrappers. Paths are pointer+length.

#ifndef BUNIX_SYSCALLS_H
#define BUNIX_SYSCALLS_H

#include <stddef.h>
#include <stdint.h>

typedef long ssize_t;

#define SYS_EXIT        0
#define SYS_WRITE       1
#define SYS_READFILE    2
#define SYS_ALLOC       3
#define SYS_WRITEFILE   4
#define SYS_READCHR     5
#define SYS_YIELD       6
#define SYS_CREATE      7
#define SYS_REMOVE      8
#define SYS_REaddir     9
#define SYS_HALT        10
#define SYS_REBOOT      35
#define SYS_SYNC        36
#define SYS_SPAWN       11
#define SYS_ALIVE       12
#define SYS_FRESH       13
#define SYS_SPAWN_SHARED 14
#define SYS_APPEND      15
#define SYS_STAT        16
#define SYS_SCREEN      17
#define SYS_CHDIR       18
#define SYS_PWD         19
#define SYS_PS          20
#define SYS_KILL        21
#define SYS_READAT      22
#define SYS_WRITEAT     23
#define SYS_REDIRECT    24
#define SYS_PANIC       25
#define SYS_FAULT       26
#define SYS_MILLIS      27
#define SYS_SURFACE_NEW 28
#define SYS_SURFACE_MAP 29
#define SYS_SURFACE_RELEASE 30
#define SYS_WAIT        31
#define SYS_BELL        32
#define SYS_SESSIONS    33
#define SYS_STATUS      37
#define SYS_SIGPEND     38
#define SYS_SYMLINK     39
#define SYS_CHMOD       40
#define SYS_PEEKIN      41
#define SYS_CHOWN       42
#define SYS_GETPID      43
#define SYS_SETFG       44
#define SYS_SLEEP       45
#define SYS_ALARM       46
#define SYS_SOCKET      47
#define SYS_BIND        48
#define SYS_LISTEN      49
#define SYS_ACCEPT      50
#define SYS_CONNECT     51
#define SYS_SENDTO      52
#define SYS_RECVFROM    53
#define SYS_SOCKCLOSE   54
#define SYS_POLLNET     55
#define SYS_NETINFO     56
#define SYS_NETSET      57
#define SYS_GETRANDOM  58
#define SYS_SHUTDOWN   59
#define SYS_RENAME     60

#define BUNIX_PANIC_MAGIC 0x42554E49u

static inline uint64_t syscall0(uint64_t n) {
    uint64_t ret;
    __asm__ volatile ("int $0x80" : "=a"(ret) : "a"(n) : "rcx", "r11", "memory");
    return ret;
}

static inline uint64_t syscall1(uint64_t n, uint64_t a1) {
    uint64_t ret;
    __asm__ volatile ("int $0x80" : "=a"(ret) : "a"(n), "D"(a1) : "rcx", "r11", "memory");
    return ret;
}

static inline uint64_t syscall2(uint64_t n, uint64_t a1, uint64_t a2) {
    uint64_t ret;
    __asm__ volatile ("int $0x80" : "=a"(ret) : "a"(n), "D"(a1), "S"(a2) : "rcx", "r11", "memory");
    return ret;
}

static inline uint64_t syscall3(uint64_t n, uint64_t a1, uint64_t a2, uint64_t a3) {
    uint64_t ret;
    __asm__ volatile ("int $0x80" : "=a"(ret) : "a"(n), "D"(a1), "S"(a2), "d"(a3) : "rcx", "r11", "memory");
    return ret;
}

static inline uint64_t syscall4(uint64_t n, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4) {
    uint64_t ret;
    __asm__ volatile ("int $0x80" : "=a"(ret) : "a"(n), "D"(a1), "S"(a2), "d"(a3), "c"(a4) : "r11", "memory");
    return ret;
}

static inline uint64_t syscall5(uint64_t n, uint64_t a1, uint64_t a2,
                                uint64_t a3, uint64_t a4, uint64_t a5) {
    uint64_t ret;
    __asm__ volatile ("movq %6, %%r8; int $0x80" : "=a"(ret)
                      : "a"(n), "D"(a1), "S"(a2), "d"(a3), "c"(a4), "r"(a5)
                      : "r8", "r11", "memory");
    return ret;
}

// Paths cross the boundary as (pointer, length), so the wrappers need the
// length without depending on the C library.
static inline uint64_t path_len(const char *p) {
    uint64_t n = 0;
    while (p[n]) n++;
    return n;
}

static inline void bunix_exit(int code) {
    syscall1(SYS_EXIT, code);
}

// To the console. There is no descriptor on the native side.
static inline ssize_t bunix_write(const void *buf, size_t len) {
    return (ssize_t)syscall2(SYS_WRITE, (uint64_t)buf, len);
}

static inline ssize_t bunix_readfile(const char *path, void *buf, size_t count) {
    uint64_t n = path_len(path);
    return (ssize_t)syscall4(SYS_READFILE, (uint64_t)path, n, (uint64_t)buf, count);
}

static inline ssize_t bunix_writefile(const char *path, const void *buf, size_t count) {
    uint64_t n = path_len(path);
    return (ssize_t)syscall4(SYS_WRITEFILE, (uint64_t)path, n, (uint64_t)buf, count);
}

static inline ssize_t bunix_appendfile(const char *path, const void *buf, size_t count) {
    uint64_t n = path_len(path);
    return (ssize_t)syscall4(SYS_APPEND, (uint64_t)path, n, (uint64_t)buf, count);
}

// Reads count bytes of a file starting at byte offset off. What a file makes
// of the offset is the file's own business: /dev/fb takes it as a pixel
// position, and /dev/kbd is a queue and goes no further.
static inline ssize_t bunix_readat(const char *path, uint64_t off,
                                   void *buf, size_t count) {
    uint64_t n = path_len(path);
    return (ssize_t)syscall5(SYS_READAT, (uint64_t)path, n, (uint64_t)buf, count, off);
}

// Writes count bytes at byte offset off.
static inline ssize_t bunix_writeat(const char *path, uint64_t off,
                                    const void *buf, size_t count) {
    uint64_t n = path_len(path);
    return (ssize_t)syscall5(SYS_WRITEAT, (uint64_t)path, n, (uint64_t)buf, count, off);
}

// Sends the output of this process to a file instead of the console. Mode 1
// empties the file first, mode 2 adds to it, and mode 0 puts the output
// back on the console.
static inline int bunix_redirect(const char *path, int mode) {
    uint64_t n = path_len(path);
    return (int)syscall3(SYS_REDIRECT, (uint64_t)path, n, (uint64_t)mode);
}

// Diagnostic calls: show the panic screen, or force a real fault into it.
// Both need the magic word, so an ordinary program cannot stop the machine.
static inline void bunix_panic(void) {
    syscall1(SYS_PANIC, BUNIX_PANIC_MAGIC);
}

static inline void bunix_fault(void) {
    syscall1(SYS_FAULT, BUNIX_PANIC_MAGIC);
}

// Size and type of a path without reading it: mode 1 means a directory.
struct bunix_stat {
    uint64_t size;
    uint32_t mode;
};

// The console size, so a program can fit itself to the screen.
static inline int bunix_screen(uint32_t *rows, uint32_t *cols) {
    return (int)syscall2(SYS_SCREEN, (uint64_t)rows, (uint64_t)cols);
}

uint64_t bunix_sys_stat(uint64_t path, uint64_t len, uint64_t sizep,
                        uint64_t modep);

static inline int bunix_stat(const char *path, struct bunix_stat *st) {
    return (int)bunix_sys_stat((uint64_t)path, path_len(path),
                               (uint64_t)&st->size, (uint64_t)&st->mode);
}

static inline int bunix_readdir(const char *path, void *buf, size_t count) {
    uint64_t n = path_len(path);
    return (int)syscall4(SYS_REaddir, (uint64_t)path, n, (uint64_t)buf, count);
}

static inline int bunix_create(const char *path, int isdir) {
    uint64_t n = path_len(path);
    return (int)syscall3(SYS_CREATE, (uint64_t)path, n, isdir);
}

static inline int bunix_remove(const char *path) {
    uint64_t n = path_len(path);
    return (int)syscall2(SYS_REMOVE, (uint64_t)path, n);
}

static inline int bunix_readchr(void) {
    return (int)syscall0(SYS_READCHR);
}

static inline void bunix_yield(void) {
    syscall0(SYS_YIELD);
}

// Runs any queued signal handlers. Implemented by the C runtime (stubs.c);
// called at read/write boundaries so delivery is prompt.
void bunix_dispatch_signals(void);

static inline uint8_t *bunix_alloc(uint64_t pages) {
    return (uint8_t *)syscall1(SYS_ALLOC, pages);
}

static inline uint64_t bunix_spawn(const char *path) {
    uint64_t n = path_len(path);
    return syscall2(SYS_SPAWN, (uint64_t)path, n);
}

static inline uint64_t bunix_spawn_shared(const char *path) {
    uint64_t n = path_len(path);
    return syscall2(SYS_SPAWN_SHARED, (uint64_t)path, n);
}

static inline int bunix_alive(uint64_t id) {
    return (int)syscall1(SYS_ALIVE, id);
}

static inline int bunix_fresh(void) {
    return (int)syscall0(SYS_FRESH);
}

static inline void bunix_halt(void) {
    syscall0(SYS_HALT);
}

static inline void bunix_reboot(void) {
    syscall0(SYS_REBOOT);
}

static inline int bunix_sync(void) {
    return (int)syscall0(SYS_SYNC);
}

// The directory the process is in. A relative path is taken from there.
static inline int bunix_chdir(const char *path) {
    uint64_t n = path_len(path);
    return (int)syscall2(SYS_CHDIR, (uint64_t)path, n);
}

// Where the process is. The path is written into the buffer and its length
// is returned, or zero when it does not fit.
static inline size_t bunix_pwd(char *buf, size_t count) {
    return (size_t)syscall2(SYS_PWD, (uint64_t)buf, count);
}

// The processes that are running, one per line.
static inline size_t bunix_ps(char *buf, size_t count) {
    return (size_t)syscall2(SYS_PS, (uint64_t)buf, count);
}

// Stops a process.
static inline int bunix_kill(uint64_t id) {
    return (int)syscall1(SYS_KILL, id);
}

// Queues a signal for a process; its own runtime delivers it.
static inline int bunix_sigsend(uint64_t id, uint64_t sig) {
    return (int)syscall2(SYS_KILL, id, sig);
}

// The exit code of a finished process, or ~0 while it still runs.
static inline uint64_t bunix_status(uint64_t id) {
    return syscall1(SYS_STATUS, id);
}

// The signals queued for this process, collected and cleared.
static inline uint64_t bunix_sigpending(void) {
    return syscall0(SYS_SIGPEND);
}

// Sleeps ms millis; a zero wait just yields. Returns 0 when the time is
// up, 1 when a signal woke it early (millis left go to rem).
static inline uint64_t bunix_sleep_ms(uint64_t ms, uint64_t *rem) {
    if (ms == 0) return syscall0(SYS_YIELD);
    uint64_t ret, left = 0;
    __asm__ volatile ("int $0x80" : "=a"(ret), "=d"(left)
                      : "a"((uint64_t)SYS_SLEEP), "D"(ms)
                      : "rcx", "r11", "memory");
    if (rem) *rem = left;
    return ret;
}

// Waits until a signal arrives.
static inline uint64_t bunix_pause(void) {
    return syscall2(SYS_SLEEP, 0, 0);
}

static inline uint64_t bunix_alarm(uint64_t secs) {
    return syscall1(SYS_ALARM, secs);
}

// The next input byte queued for whoever owns the keyboard, or zero.
static inline int bunix_peekchr(void) {
    return (int)syscall0(SYS_PEEKIN);
}

static inline int bunix_symlink(const char *target, const char *path) {
    return (int)syscall4(SYS_SYMLINK, (uint64_t)path, path_len(path),
                         (uint64_t)target, path_len(target));
}

static inline int bunix_chmod(const char *path, uint64_t mode) {
    return (int)syscall3(SYS_CHMOD, (uint64_t)path, path_len(path), mode);
}

static inline int bunix_chown(const char *path, uint64_t uid) {
    return (int)syscall3(SYS_CHOWN, (uint64_t)path, path_len(path), uid);
}

static inline uint64_t bunix_mypid(void) {
    return syscall0(SYS_GETPID);
}

static inline int bunix_setfg(uint64_t id) {
    return (int)syscall1(SYS_SETFG, id);
}

// Shared drawing surfaces: make one, map the same frames into this process,
// and give the frames back when the compositor is done with the window.
static inline uint64_t bunix_surface_new(uint32_t w, uint32_t h) {
    return syscall2(SYS_SURFACE_NEW, w, h);
}

static inline uint32_t *bunix_surface_map(uint64_t id) {
    return (uint32_t *)syscall1(SYS_SURFACE_MAP, id);
}

static inline int bunix_surface_release(uint64_t id) {
    return (int)syscall1(SYS_SURFACE_RELEASE, id);
}

// Tagged session records. WAIT parks the caller until the generation moves on
// from `gen`, returning the new generation, or ~0 on timeout or a bad session.
// Pass ~0 as the session to mean "the session this program is in". BELL writes
// a new tag and wakes waiters. SESSIONS reads the text listing of records.
static inline uint64_t bunix_wait(uint64_t ses, uint64_t gen,
                                  uint64_t timeout_ms) {
    return syscall3(SYS_WAIT, ses, gen, timeout_ms);
}

static inline uint64_t bunix_bell(uint64_t ses, const char *tag) {
    uint64_t n = path_len(tag);
    return syscall3(SYS_BELL, (uint64_t)tag, n, ses);
}

static inline size_t bunix_sessions(char *buf, size_t count) {
    return (size_t)syscall2(SYS_SESSIONS, (uint64_t)buf, count);
}

// Sockets. Ips and ports are host-order values here, not wire order.
static inline uint64_t bunix_socket(uint64_t kind) {
    return syscall1(SYS_SOCKET, kind);
}

static inline int bunix_bind(uint64_t sock, uint32_t ip, uint64_t port) {
    return (int)syscall3(SYS_BIND, sock, ip, port);
}

static inline int bunix_listen(uint64_t sock, uint64_t backlog) {
    return (int)syscall2(SYS_LISTEN, sock, backlog);
}

static inline uint64_t bunix_accept(uint64_t sock) {
    return syscall1(SYS_ACCEPT, sock);
}

static inline int bunix_connect(uint64_t sock, uint32_t ip, uint64_t port) {
    return (int)syscall3(SYS_CONNECT, sock, ip, port);
}

static inline long bunix_sendto(uint64_t sock, const void *buf, size_t len,
                                uint32_t ip, uint64_t port) {
    return (long)syscall5(SYS_SENDTO, sock, (uint64_t)buf, len, ip, port);
}

static inline long bunix_recvfrom(uint64_t sock, void *buf, size_t len,
                                  uint32_t *ip_out, uint16_t *port_out) {
    return (long)syscall5(SYS_RECVFROM, sock, (uint64_t)buf, len,
                          (uint64_t)ip_out, (uint64_t)port_out);
}

static inline int bunix_sock_shutdown(uint64_t sock, uint64_t how) {
    return (int)syscall2(SYS_SHUTDOWN, sock, how);
}

static inline int bunix_sockclose(uint64_t sock) {
    return (int)syscall1(SYS_SOCKCLOSE, sock);
}

static inline int bunix_pollnet(uint64_t sock, uint64_t writable) {
    return (int)syscall2(SYS_POLLNET, sock, writable);
}

static inline size_t bunix_netinfo(char *buf, size_t len) {
    return (size_t)syscall2(SYS_NETINFO, (uint64_t)buf, len);
}

static inline void bunix_netset(uint32_t ip, uint32_t mask, uint32_t gw,
                                uint32_t dns) {
    syscall4(SYS_NETSET, ip, mask, gw, dns);
}

#endif