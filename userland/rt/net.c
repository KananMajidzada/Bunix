/* net.c - BSD sockets over the Bunix socket syscalls.
 *
 * Kernel socket ids are 0..31; this layer hands out fds from 1000 up
 * so they never collide with the file descriptors posix.c manages.
 * read/write/close/poll on such an fd are routed back here.
 */

#include <arpa/inet.h>
#include <netdb.h>
#include <poll.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include "syscalls.h"

static uint64_t millis_now(void) { return syscall0(SYS_MILLIS); }

int bunix_sock_closefd(int fd);
static uint32_t local_ip_from_cfg(void);

#define SOCKFD_BASE 1000
#define MAXKERN 32
#define SOCK_DEAD (-2)

static uint8_t kern_used[MAXKERN];
static uint8_t kern_type[MAXKERN];
static uint32_t kern_lip[MAXKERN];
static uint16_t kern_lport[MAXKERN];
static uint32_t kern_rip[MAXKERN];
static uint16_t kern_rport[MAXKERN];

static int fd_to_kern(int fd) {
    int k = fd - SOCKFD_BASE;
    if (k < 0 || k >= MAXKERN || !kern_used[k]) return -1;
    return k;
}

int bunix_is_sockfd(int fd) { return fd_to_kern(fd) >= 0; }

static void fill_addr(struct sockaddr *addr, socklen_t *len,
                      uint32_t ip, uint16_t port) {
    if (!addr) return;
    struct sockaddr_in *sin = (struct sockaddr_in *)addr;
    memset(sin, 0, sizeof(*sin));
    sin->sin_family = AF_INET;
    sin->sin_port = port;
    sin->sin_addr.s_addr = ip;
    if (len) *len = sizeof(*sin);
}

int socket(int domain, int type, int protocol) {
    if (domain != AF_INET && domain != AF_UNSPEC) return -1;
    uint64_t kind;
    if (type == SOCK_STREAM) kind = 1;
    else if (type == SOCK_DGRAM) kind = 2;
    else if (type == 3 || protocol == IPPROTO_ICMP) kind = 3;
    else return -1;
    uint64_t id = bunix_socket(kind);
    if (id == ~(uint64_t)0 || id >= MAXKERN) return -1;
    kern_used[id] = 1;
    kern_type[id] = (uint8_t)kind;
    kern_lip[id] = 0;
    kern_lport[id] = 0;
    kern_rip[id] = 0;
    kern_rport[id] = 0;
    return SOCKFD_BASE + (int)id;
}

int bind(int fd, const struct sockaddr *addr, socklen_t len) {
    (void)len;
    int k = fd_to_kern(fd);
    if (k < 0 || !addr) return -1;
    const struct sockaddr_in *sin = (const struct sockaddr_in *)addr;
    if (!bunix_bind((uint64_t)k, sin->sin_addr.s_addr, sin->sin_port))
        return -1;
    kern_lip[k] = sin->sin_addr.s_addr;
    kern_lport[k] = sin->sin_port;
    return 0;
}

int listen(int fd, int backlog) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    return bunix_listen((uint64_t)k, (uint64_t)backlog) ? 0 : -1;
}

int accept(int fd, struct sockaddr *addr, socklen_t *len) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    for (;;) {
        bunix_dispatch_signals();
        uint64_t id = bunix_accept((uint64_t)k);
        if (id != ~(uint64_t)0 && id < MAXKERN) {
            kern_used[id] = 1;
            kern_type[id] = kern_type[k];
            kern_lip[id] = kern_lip[k];
            kern_lport[id] = kern_lport[k];
            kern_rip[id] = 0;
            kern_rport[id] = 0;
            fill_addr(addr, len, 0, 0);
            return SOCKFD_BASE + (int)id;
        }
        bunix_yield();
    }
}

int connect(int fd, const struct sockaddr *addr, socklen_t len) {
    (void)len;
    int k = fd_to_kern(fd);
    if (k < 0 || !addr) return -1;
    const struct sockaddr_in *sin = (const struct sockaddr_in *)addr;
    if (!bunix_connect((uint64_t)k, sin->sin_addr.s_addr, sin->sin_port))
        return -1;
    kern_rip[k] = sin->sin_addr.s_addr;
    kern_rport[k] = sin->sin_port;
    if (kern_type[k] != 1) return 0; /* udp/raw: done */
    uint64_t end = millis_now() + 30000;
    while (millis_now() < end) {
        bunix_dispatch_signals();
        if (bunix_pollnet((uint64_t)k, 1)) return 0; /* established */
        if (bunix_pollnet((uint64_t)k, 0)) return -1; /* reset/closed */
        bunix_yield();
    }
    return -1;
}

ssize_t sendto(int fd, const void *buf, size_t len, int flags,
               const struct sockaddr *addr, socklen_t addrlen) {
    (void)flags; (void)addrlen;
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    uint32_t ip = 0;
    uint16_t port = 0;
    if (addr) {
        const struct sockaddr_in *sin = (const struct sockaddr_in *)addr;
        ip = sin->sin_addr.s_addr;
        port = sin->sin_port;
    }
    long n = bunix_sendto((uint64_t)k, buf, len, ip, port);
    return n < 0 ? -1 : (ssize_t)n;
}

ssize_t recvfrom(int fd, void *buf, size_t len, int flags,
                 struct sockaddr *addr, socklen_t *addrlen) {
    (void)flags;
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    uint32_t ip = 0;
    uint16_t port = 0;
    for (;;) {
        bunix_dispatch_signals();
        long n = bunix_recvfrom((uint64_t)k, buf, len, &ip, &port);
        if (n >= 0) {
            fill_addr(addr, addrlen, ip, port);
            return (ssize_t)n;
        }
        if (n == SOCK_DEAD) return -1;
        bunix_yield();
    }
}

ssize_t send(int fd, const void *buf, size_t len, int flags) {
    return sendto(fd, buf, len, flags, NULL, 0);
}

ssize_t recv(int fd, void *buf, size_t len, int flags) {
    return recvfrom(fd, buf, len, flags, NULL, NULL);
}

int shutdown(int fd, int how) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    return bunix_sock_shutdown((uint64_t)k, (uint64_t)how);
}

int setsockopt(int fd, int level, int optname, const void *optval,
               socklen_t optlen) {
    (void)level; (void)optname; (void)optval; (void)optlen;
    if (fd_to_kern(fd) < 0) return -1;
    return 0; /* accepted, nothing to tune */
}

int getsockopt(int fd, int level, int optname, void *optval,
               socklen_t *optlen) {
    (void)level; (void)optname;
    if (fd_to_kern(fd) < 0) return -1;
    if (optval && optlen && *optlen >= 4) {
        *(int *)optval = 0;
        *optlen = 4;
    }
    return 0;
}

int getpeername(int fd, struct sockaddr *addr, socklen_t *len) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    fill_addr(addr, len, kern_rip[k], kern_rport[k]);
    return 0;
}

int getsockname(int fd, struct sockaddr *addr, socklen_t *len) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    uint32_t ip = kern_lip[k];
    if (ip == 0) ip = local_ip_from_cfg();
    fill_addr(addr, len, ip, kern_lport[k]);
    return 0;
}

/* --- routed from posix.c read/write/close and stubs.c poll --- */

int bunix_sock_closefd(int fd) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    bunix_sockclose((uint64_t)k);
    kern_used[k] = 0;
    return 0;
}

int bunix_sock_readable(int fd) {
    int k = fd_to_kern(fd);
    if (k < 0) return 0;
    return bunix_pollnet((uint64_t)k, 0);
}

int bunix_sock_writable(int fd) {
    int k = fd_to_kern(fd);
    if (k < 0) return 0;
    return bunix_pollnet((uint64_t)k, 1);
}

ssize_t bunix_sock_read(int fd, void *buf, size_t count) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    for (;;) {
        bunix_dispatch_signals();
        uint32_t ip = 0;
        uint16_t port = 0;
        long n = bunix_recvfrom((uint64_t)k, buf, count, &ip, &port);
        if (n >= 0) return (ssize_t)n; /* 0 = TCP EOF */
        if (n == SOCK_DEAD) return -1;
        bunix_yield();
    }
}

ssize_t bunix_sock_write(int fd, const void *buf, size_t count) {
    int k = fd_to_kern(fd);
    if (k < 0) return -1;
    size_t done = 0;
    uint64_t end = millis_now() + 30000;
    while (done < count) {
        bunix_dispatch_signals();
        long n = bunix_sendto((uint64_t)k, (const char *)buf + done,
                              count - done, 0, 0);
        if (n > 0) {
            done += (size_t)n;
            continue;
        }
        if (n == SOCK_DEAD || millis_now() >= end) break;
        bunix_yield();
    }
    if (done == 0) return -1;
    return (ssize_t)done;
}

/* --- address text helpers --- */

uint32_t inet_addr(const char *cp) {
    uint32_t ip = 0;
    for (int part = 0; part < 4; part++) {
        if (*cp < '0' || *cp > '9') return 0xFFFFFFFFu;
        uint32_t v = 0;
        while (*cp >= '0' && *cp <= '9') {
            v = v * 10 + (uint32_t)(*cp - '0');
            if (v > 255) return 0xFFFFFFFFu;
            cp++;
        }
        ip = (ip << 8) | v;
        if (part < 3) {
            if (*cp != '.') return 0xFFFFFFFFu;
            cp++;
        }
    }
    if (*cp != '\0') return 0xFFFFFFFFu;
    return ip;
}

char *inet_ntoa(struct in_addr in) {
    static char buf[16];
    uint32_t ip = in.s_addr;
    char *p = buf;
    for (int part = 0; part < 4; part++) {
        uint32_t v = (ip >> (24 - 8 * part)) & 0xFF;
        char tmp[4];
        int n = 0;
        if (v == 0) tmp[n++] = '0';
        while (v) {
            tmp[n++] = (char)('0' + (v % 10));
            v /= 10;
        }
        while (n > 0) *p++ = tmp[--n];
        if (part < 3) *p++ = '.';
    }
    *p = '\0';
    return buf;
}

int inet_pton(int af, const char *src, void *dst) {
    if (af != AF_INET) return -1;
    uint32_t ip = inet_addr(src);
    if (ip == 0xFFFFFFFFu) return 0;
    memcpy(dst, &ip, 4);
    return 1;
}

const char *inet_ntop(int af, const void *src, char *dst, socklen_t size) {
    if (af != AF_INET || size < 16) return NULL;
    uint32_t ip;
    memcpy(&ip, src, 4);
    struct in_addr in;
    in.s_addr = ip;
    strcpy(dst, inet_ntoa(in));
    return dst;
}

/* --- DNS --- */

static int read_cfg_fields(uint32_t *fields) {
    char buf[96];
    ssize_t n = bunix_readfile("/dev/netcfg", buf, sizeof(buf) - 1);
    if (n <= 0) return 0;
    buf[n] = '\0';
    int got = 0;
    char *p = buf;
    while (*p && got < 4) {
        while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
        if (!*p) break;
        uint32_t v = 0;
        int ok = 1;
        for (int part = 0; part < 4; part++) {
            uint32_t octet = 0;
            int digits = 0;
            while (*p >= '0' && *p <= '9') {
                octet = octet * 10 + (uint32_t)(*p - '0');
                p++;
                digits++;
                if (octet > 255) { ok = 0; break; }
            }
            if (digits == 0 || !ok || octet > 255) { ok = 0; break; }
            v = (v << 8) | octet;
            if (part < 3) {
                if (*p != '.') { ok = 0; break; }
                p++;
            }
        }
        if (!ok) break;
        fields[got++] = v;
    }
    return got;
}

uint32_t bunix_dns_addr(void) {
    uint32_t fields[4] = {0, 0, 0, 0};
    int got = read_cfg_fields(fields);
    if (got == 4 && fields[3]) return fields[3];
    if (got >= 3 && fields[2]) return fields[2];
    return 0x0A000203u;
}

static uint32_t local_ip_from_cfg(void) {
    uint32_t fields[4] = {0, 0, 0, 0};
    if (read_cfg_fields(fields) >= 1 && fields[0]) return fields[0];
    return 0x0A00020Fu;
}

static int dns_resolve(const char *name, uint32_t *out_ip) {
    /* numeric dotted quad? */
    uint32_t numeric = inet_addr(name);
    if (numeric != 0xFFFFFFFFu) {
        *out_ip = numeric;
        return 0;
    }
    uint32_t dns = bunix_dns_addr();
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    static unsigned char query[256];
    static unsigned char resp[512];
    uint16_t qid = (uint16_t)(millis_now() ^ 0x51F3u);
    query[0] = (unsigned char)(qid >> 8);
    query[1] = (unsigned char)qid;
    query[2] = 0x01; /* RD */
    query[3] = 0;
    query[4] = 0;
    query[5] = 1; /* qdcount */
    query[6] = 0;
    query[7] = 0;
    query[8] = 0;
    query[9] = 0;
    query[10] = 0;
    query[11] = 0;
    size_t o = 12;
    const char *s = name;
    while (*s) {
        const char *dot = s;
        while (*dot && *dot != '.') dot++;
        size_t lab = (size_t)(dot - s);
        if (lab == 0 || lab > 63 || o + lab + 1 >= sizeof(query)) {
            close(fd);
            return -1;
        }
        query[o++] = (unsigned char)lab;
        memcpy(query + o, s, lab);
        o += lab;
        s = (*dot == '.') ? dot + 1 : dot;
    }
    if (o + 5 > sizeof(query)) {
        close(fd);
        return -1;
    }
    query[o++] = 0;
    query[o++] = 0;
    query[o++] = 1; /* A */
    query[o++] = 0;
    query[o++] = 1; /* IN */

    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    dst.sin_port = 53;
    dst.sin_addr.s_addr = dns;
    if (sendto(fd, query, o, 0, (struct sockaddr *)&dst, sizeof(dst)) < 0) {
        close(fd);
        return -1;
    }
    uint64_t end = millis_now() + 4000;
    ssize_t n = -1;
    int k = fd_to_kern(fd);
    while (millis_now() < end) {
        struct sockaddr_in from;
        socklen_t fromlen = sizeof(from);
        bunix_dispatch_signals();
        if (!bunix_pollnet((uint64_t)k, 0)) {
            bunix_yield();
            continue;
        };
        memset(&from, 0, sizeof(from));
        n = recvfrom(fd, resp, sizeof(resp), 0,
                     (struct sockaddr *)&from, &fromlen);
        if (n >= 12 && from.sin_addr.s_addr == dns && from.sin_port == 53)
            break;
        n = -1;
    }
    close(fd);
    if (n < 12) return -1;
    if (resp[0] != query[0] || resp[1] != query[1]) return -1;
    if ((resp[2] & 0x80) == 0) return -1;
    if (resp[3] & 0x0F) return -1;
    size_t pos = 12;
    int qd = (resp[4] << 8) | resp[5];
    for (int q = 0; q < qd; q++) {
        while (pos < (size_t)n && resp[pos] != 0) {
            unsigned char lab = resp[pos++];
            if (lab > 63 || pos + lab > (size_t)n) return -1;
            pos += lab;
        }
        if (pos + 5 > (size_t)n || resp[pos] != 0) return -1;
        pos += 5;
    }
    int an = (resp[6] << 8) | resp[7];
    for (int a = 0; a < an; a++) {
        if (pos >= (size_t)n) return -1;
        if ((resp[pos] & 0xC0) == 0xC0) {
            if (pos + 2 > (size_t)n) return -1;
            pos += 2;
        } else {
            while (pos < (size_t)n && resp[pos] != 0) {
                unsigned char lab = resp[pos++];
                if (lab > 63 || pos + lab > (size_t)n) return -1;
                pos += lab;
            }
            if (pos >= (size_t)n) return -1;
            pos += 1;
        }
        if (pos + 10 > (size_t)n) return -1;
        int type = (resp[pos] << 8) | resp[pos + 1];
        int rdlen = (resp[pos + 8] << 8) | resp[pos + 9];
        pos += 10;
        if ((size_t)rdlen > (size_t)n - pos) return -1;
        if (type == 1 && rdlen == 4) {
            *out_ip = (uint32_t)resp[pos] << 24 | resp[pos + 1] << 16
                | resp[pos + 2] << 8 | resp[pos + 3];
            return 0;
        }
        pos += (size_t)rdlen;
    }
    return -1;
}

static uint16_t resolve_service(const char *service) {
    if (!service) return 0;
    struct {
        const char *name;
        uint16_t port;
    } known[] = {{"http", 80}, {"https", 443}, {"domain", 53},
                 {"echo", 7}, {"ftp", 21}, {"ssh", 22}, {"smtp", 25}};
    for (size_t i = 0; i < sizeof(known) / sizeof(known[0]); i++)
        if (strcmp(service, known[i].name) == 0) return known[i].port;
    uint32_t v = 0;
    for (const char *p = service; *p >= '0' && *p <= '9'; p++)
        v = v * 10 + (uint32_t)(*p - '0');
    return (uint16_t)v;
}

int getaddrinfo(const char *node, const char *service,
                const struct addrinfo *hints, struct addrinfo **res) {
    (void)hints;
    if (!res) return -1;
    *res = NULL;
    uint32_t ip = 0;
    if (node && (!(hints && (hints->ai_flags & AI_NUMERICHOST)))) {
        if (dns_resolve(node, &ip) < 0) return EAI_NONAME;
    } else if (node) {
        ip = inet_addr(node);
        if (ip == 0xFFFFFFFFu) return EAI_NONAME;
    }
    struct addrinfo *ai = (struct addrinfo *)calloc(1, sizeof(*ai));
    struct sockaddr_in *sin =
        (struct sockaddr_in *)calloc(1, sizeof(*sin));
    if (!ai || !sin) {
        free(ai);
        free(sin);
        return EAI_SYSTEM;
    }
    sin->sin_family = AF_INET;
    sin->sin_port = resolve_service(service);
    sin->sin_addr.s_addr = ip;
    ai->ai_family = AF_INET;
    ai->ai_socktype = hints ? hints->ai_socktype : 0;
    ai->ai_addrlen = sizeof(*sin);
    ai->ai_addr = (struct sockaddr *)sin;
    *res = ai;
    return 0;
}

void freeaddrinfo(struct addrinfo *res) {
    while (res) {
        struct addrinfo *next = res->ai_next;
        free(res->ai_addr);
        free(res);
        res = next;
    }
}

const char *gai_strerror(int errnum) {
    (void)errnum;
    return "name resolution failed";
}

struct hostent *gethostbyname(const char *name) {
    static struct hostent he;
    static char hname[128];
    static char addr_bytes[4];
    static char *addr_list[2];
    static char *aliases[1];
    uint32_t ip = 0;
    if (dns_resolve(name, &ip) < 0) return NULL;
    strncpy(hname, name, sizeof(hname) - 1);
    hname[sizeof(hname) - 1] = '\0';
    memcpy(addr_bytes, &ip, 4);
    addr_list[0] = addr_bytes;
    addr_list[1] = NULL;
    aliases[0] = NULL;
    he.h_name = hname;
    he.h_aliases = aliases;
    he.h_addrtype = AF_INET;
    he.h_length = 4;
    he.h_addr_list = addr_list;
    return &he;
}
