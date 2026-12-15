// stubs.c - unimplemented C library bits; fail plainly.

#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <signal.h>
#include "syscalls.h"
#include "poll.h"

static uint64_t millis_now(void) { return syscall0(SYS_MILLIS); }

/* socket fds live in net.c (1000+); routed here. */
int bunix_is_sockfd(int fd);
ssize_t bunix_sock_read(int fd, void *buf, size_t count);
ssize_t bunix_sock_write(int fd, const void *buf, size_t count);
int bunix_sock_closefd(int fd);
int bunix_sock_readable(int fd);
int bunix_sock_writable(int fd);


// --- errno ---

static int the_errno;

int *__errno_location(void) { return &the_errno; }


void __assert_fail(const char *expr, const char *file, int line) {
    fprintf(stderr, "%s:%d: assertion failed: %s\n", file, line, expr);
    abort();
}

// --- the dynamic loader ---
//
// Bunix has no shared objects. Returning failure is the honest answer: a
// program that asks to load one at run time is asking for something this
// system does not do.

void *dlopen(const char *path, int flags) {
    if (path) errno = ENOSYS;
    return NULL;
}

int dlclose(void *handle) { (void)handle; return -1; }

void *dlsym(void *handle, const char *name) {
    (void)handle;
    (void)name;
    return NULL;
}

char *dlerror(void) { return "Bunix has no dynamic loader"; }

// --- running other programs ---
//
// There is no exec that replaces this image, so execvp runs the child to
// completion and leaves with its status. That is the same thing a parent
// sees either way, which is what tcc -run and system() actually want.

static int reaped_pid[16];

int waitpid(int pid, int *status, int options) {
    int nohang = (options & 1) != 0;
    for (;;) {
        if (pid > 0) {
            if (pid >= 16) return -1;
            uint64_t st = bunix_status((uint64_t)pid);
            if (st != ~(uint64_t)0) {
                if (status) *status = (int)(st << 8);
                reaped_pid[pid - 1] = 1;
                bunix_dispatch_signals();
                return pid;
            }
            if (nohang) return 0;
        } else if (pid == -1) {
            int id;
            for (id = 1; id < 16; id++) {
                if (reaped_pid[id - 1]) continue;
                uint64_t st = bunix_status((uint64_t)id);
                if (st != ~(uint64_t)0) {
                    if (status) *status = (int)(st << 8);
                    reaped_pid[id - 1] = 1;
                    return id;
                }
            }
            if (nohang) return 0;
        } else {
            return -1;
        }
        bunix_dispatch_signals();
        bunix_yield();
    }
}

int execvp(const char *file, char *const argv[]) {
    static char line[512];
    size_t n = 0;
    const char *first = (argv && argv[0]) ? argv[0] : file;
    int i;
    for (i = 0; i < 32; i++) {
        const char *w = (i == 0) ? first : (argv ? argv[i] : NULL);
        if (!w) break;
        if (i > 0 && n < sizeof(line) - 1) line[n++] = ' ';
        while (*w && n < sizeof(line) - 1) line[n++] = *w++;
    }
    line[n] = '\0';
    if (n == 0) return -1;
    int j;
    for (j = 0; j < 16; j++) reaped_pid[j] = 0;
    uint64_t pid = bunix_spawn_shared(line);
    if (pid == ~(uint64_t)0) return -1;
    while (bunix_alive(pid)) {
        bunix_dispatch_signals();
        bunix_yield();
    }
    uint64_t st = bunix_status(pid);
    exit(st == ~(uint64_t)0 ? 0 : (int)st);
    return -1;
}

int execv(const char *path, char *const argv[]) {
    return execvp(path, argv);
}

// --- signals ---
//
// The kernel queues signals in a mask; this runtime owns the handlers and
// runs them at read/write boundaries and inside poll/waitpid loops. A
// signal with no handler takes its default action.

static sighandler_t handlers[32];
static unsigned long handler_flags[32];
static unsigned long sig_blocked;
static unsigned long sig_held;
static int in_dispatch;

static int default_kills(int sig) {
    return sig == 1 || sig == 2 || sig == 3 || sig == 6 || sig == 9
        || sig == 10 || sig == 12 || sig == 14 || sig == 15;
}

void bunix_dispatch_signals(void) {
    if (in_dispatch) return;
    in_dispatch = 1;
    unsigned long m = (unsigned long)bunix_sigpending() | sig_held;
    sig_held = m & sig_blocked;
    m &= ~sig_blocked;
    int sig;
    for (sig = 1; sig < 32; sig++) {
        if (!(m & (1UL << sig))) continue;
        sighandler_t h = handlers[sig];
        if (h == SIG_IGN) continue;
        if (h == SIG_DFL) {
            if (default_kills(sig)) {
                in_dispatch = 0;
                exit(128 + sig);
            }
            continue;
        }
        if (handler_flags[sig] & SA_SIGINFO) {
            ((void (*)(int, void *, void *))h)(sig, NULL, NULL);
        } else {
            h(sig);
        }
    }
    in_dispatch = 0;
}

int sigemptyset(sigset_t *set) { if (set) set->bits = 0; return 0; }
int sigfillset(sigset_t *set) { if (set) set->bits = ~0UL; return 0; }
int sigaddset(sigset_t *set, int n) {
    if (!set || n < 1 || n > 31) return -1;
    set->bits |= (1UL << n);
    return 0;
}
int sigdelset(sigset_t *set, int n) {
    if (!set || n < 1 || n > 31) return -1;
    set->bits &= ~(1UL << n);
    return 0;
}
int sigismember(const sigset_t *set, int n) {
    if (!set || n < 1 || n > 31) return 0;
    return (set->bits & (1UL << n)) != 0;
}

int sigprocmask(int how, const sigset_t *set, sigset_t *old) {
    if (old) old->bits = sig_blocked;
    if (!set) return 0;
    if (how == SIG_BLOCK) sig_blocked |= set->bits;
    else if (how == SIG_UNBLOCK) sig_blocked &= ~set->bits;
    else if (how == SIG_SETMASK) sig_blocked = set->bits;
    else return -1;
    return 0;
}

int sigaction(int sig, const struct sigaction *act, struct sigaction *old) {
    if (sig < 1 || sig > 31) return -1;
    if (old) {
        old->sa_handler = handlers[sig];
        old->sa_flags = handler_flags[sig];
        old->sa_restorer = 0;
    }
    if (act) {
        handlers[sig] = act->sa_handler;
        handler_flags[sig] = act->sa_flags;
    }
    return 0;
}

sighandler_t signal(int sig, sighandler_t handler) {
    if (sig < 1 || sig > 31) return SIG_ERR;
    sighandler_t old = handlers[sig];
    handlers[sig] = handler;
    handler_flags[sig] = 0;
    return old;
}

int kill(int pid, int sig) {
    if (pid <= 0 || sig < 0 || sig > 31) return -1;
    if (sig == 0) return bunix_alive((uint64_t)pid) ? 0 : -1;
    if (sig != 9 && (uint64_t)pid == bunix_mypid()) {
        if (!bunix_sigsend((uint64_t)pid, (uint64_t)sig)) return -1;
        bunix_dispatch_signals();
        return 0;
    }
    return bunix_sigsend((uint64_t)pid, (uint64_t)sig) ? 0 : -1;
}

int mprotect(void *addr, size_t len, int prot) {
    (void)addr; (void)len; (void)prot;
    return 0;   // pages here are already writable, so nothing to do
}

// poll: regular descriptors are buffered whole by this runtime, so they
// are always ready; keyboard input is the one real wait.
int poll(struct pollfd *fds, unsigned long nfds, int timeout) {
    if (nfds == 0) {
        if (timeout > 0) {
            uint64_t end = millis_now() + (uint64_t)timeout;
            while (millis_now() < end) {
                bunix_dispatch_signals();
                bunix_yield();
            }
        }
        return 0;
    }
    uint64_t deadline = timeout < 0 ? ~(uint64_t)0
                                   : millis_now() + (uint64_t)timeout;
    for (;;) {
        bunix_dispatch_signals();
        int ready = 0;
        unsigned long i;
        for (i = 0; i < nfds; i++) {
            fds[i].revents = 0;
            if (fds[i].fd == 0) {
                if (bunix_peekchr()) fds[i].revents |= 0x001;
            } else if (fds[i].fd == 1 || fds[i].fd == 2) {
                fds[i].revents |= 0x004;
            } else if (bunix_is_sockfd(fds[i].fd)) {
                if ((fds[i].events & 0x001) && bunix_sock_readable(fds[i].fd))
                    fds[i].revents |= 0x001;
                if ((fds[i].events & 0x004) && bunix_sock_writable(fds[i].fd))
                    fds[i].revents |= 0x004;
                if (fds[i].revents == 0 && (fds[i].events & 0x001) &&
                    bunix_sock_readable(fds[i].fd))
                    fds[i].revents |= 0x001;
            } else if (fds[i].fd > 2) {
                fds[i].revents = 0x001 | 0x004;
            }
            if (fds[i].revents) ready++;
        }
        if (ready) return ready;
        if (timeout == 0 || millis_now() >= deadline) return 0;
        bunix_yield();
    }
}


// --- process things that do not apply ---

int getpagesize(void) { return 4096; }
long sysconf(int name) {
    switch (name) {
    case 2: return 100;        // _SC_OPEN_MAX, an honest small number
    case 3: return 1;          // _SC_NPROCESSORS_ONLN
    default: return -1;
    }
}
