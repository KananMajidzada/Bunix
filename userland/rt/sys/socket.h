/* sys/socket.h - sockets for the Bunix C runtime.
 *
 * Byte order note: sin_port and s_addr are host order on Bunix, and
 * htons/ntohs/htonl/ntohl are the identity. Everything compiled for
 * Bunix uses these headers, so it stays consistent; nothing here is
 * meant to interoperate with a foreign binary layout.
 */

#ifndef BUNIX_SYS_SOCKET_H
#define BUNIX_SYS_SOCKET_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

typedef unsigned int socklen_t;

#define AF_INET 2
#define AF_UNSPEC 0

#define SOCK_STREAM 1
#define SOCK_DGRAM 2

#define IPPROTO_ICMP 1
#define IPPROTO_TCP 6
#define IPPROTO_UDP 17

#define SOL_SOCKET 1
#define SO_REUSEADDR 2
#define SO_KEEPALIVE 9

struct in_addr {
    uint32_t s_addr; /* host order, see header note */
};

struct sockaddr {
    unsigned short sa_family;
    char sa_data[14];
};

struct sockaddr_in {
    unsigned short sin_family;
    uint16_t sin_port; /* host order */
    struct in_addr sin_addr;
    unsigned char sin_zero[8];
};

#define htons(x) ((uint16_t)(x))
#define ntohs(x) ((uint16_t)(x))
#define htonl(x) ((uint32_t)(x))
#define ntohl(x) ((uint32_t)(x))

int socket(int domain, int type, int protocol);
int bind(int fd, const struct sockaddr *addr, socklen_t len);
int listen(int fd, int backlog);
int accept(int fd, struct sockaddr *addr, socklen_t *len);
int connect(int fd, const struct sockaddr *addr, socklen_t len);
ssize_t send(int fd, const void *buf, size_t len, int flags);
ssize_t recv(int fd, void *buf, size_t len, int flags);
ssize_t sendto(int fd, const void *buf, size_t len, int flags,
               const struct sockaddr *addr, socklen_t addrlen);
ssize_t recvfrom(int fd, void *buf, size_t len, int flags,
                 struct sockaddr *addr, socklen_t *addrlen);
int shutdown(int fd, int how);
int setsockopt(int fd, int level, int optname, const void *optval,
               socklen_t optlen);
int getsockopt(int fd, int level, int optname, void *optval,
               socklen_t *optlen);
int getpeername(int fd, struct sockaddr *addr, socklen_t *len);
int getsockname(int fd, struct sockaddr *addr, socklen_t *len);

#endif
