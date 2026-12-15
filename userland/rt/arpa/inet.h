/* arpa/inet.h - address text conversion. */

#ifndef BUNIX_ARPA_INET_H
#define BUNIX_ARPA_INET_H

#include <stdint.h>
#include <sys/types.h>
#include <sys/socket.h>

uint32_t inet_addr(const char *cp);
char *inet_ntoa(struct in_addr in);
int inet_pton(int af, const char *src, void *dst);
const char *inet_ntop(int af, const void *src, char *dst, socklen_t size);

#endif
