#ifndef BUNIX_LOCALE_H
#define BUNIX_LOCALE_H

#include <string.h>

#define LC_ALL 0
#define LC_COLLATE 1
#define LC_CTYPE 2
#define LC_MONETARY 3
#define LC_NUMERIC 4
#define LC_TIME 5

static inline char *setlocale(int category, const char *name) {
	(void)category;
	return !name || !*name || strcmp(name, "C") == 0 ? "C" : NULL;
}

#endif
