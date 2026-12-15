/* netdb.h - name lookup. Bunix resolves through the DNS server from
 * /dev/netcfg (the gateway under QEMU user networking). */

#ifndef BUNIX_NETDB_H
#define BUNIX_NETDB_H

#include <stddef.h>
#include <stdint.h>
#include <sys/socket.h>

struct addrinfo {
    int ai_flags;
    int ai_family;
    int ai_socktype;
    int ai_protocol;
    socklen_t ai_addrlen;
    struct sockaddr *ai_addr;
    char *ai_canonname;
    struct addrinfo *ai_next;
};

struct hostent {
    char *h_name;
    char **h_aliases;
    int h_addrtype;
    int h_length;
    char **h_addr_list;
};

#define AI_PASSIVE 1
#define AI_NUMERICHOST 2
#define AI_CANONNAME 4

#define EAI_NONAME -2
#define EAI_SYSTEM -11

int getaddrinfo(const char *node, const char *service,
                const struct addrinfo *hints, struct addrinfo **res);
void freeaddrinfo(struct addrinfo *res);
struct hostent *gethostbyname(const char *name);
const char *gai_strerror(int errnum);

/* so callers do not need a second trips to /dev/netcfg */
uint32_t bunix_dns_addr(void);

#endif
