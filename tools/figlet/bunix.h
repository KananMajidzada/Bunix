#include <stdio.h>
#include <string.h>

#define alloca(n) __builtin_alloca(n)
#define isascii(c) ((unsigned)(c) < 128)
#define tmpfile() ((FILE *)NULL)

static char *optarg;
static int optind, opterr;

static int getopt(int argc, char **argv, const char *opts)
{
	static int at = 1;
	const char *o;
	int c;

	if (optind == 0)
		optind = 1;
	if (at == 1) {
		if (optind >= argc || argv[optind][0] != '-' || !argv[optind][1])
			return -1;
		if (strcmp(argv[optind], "--") == 0) {
			optind++;
			return -1;
		}
	}
	c = argv[optind][at++];
	o = strchr(opts, c);
	if (!argv[optind][at] || (o && o[1] == ':')) {
		if (o && o[1] == ':') {
			if (argv[optind][at])
				optarg = &argv[optind][at];
			else if (++optind < argc)
				optarg = argv[optind];
			else
				o = NULL;
		}
		optind++;
		at = 1;
	}
	return o && c != ':' ? c : '?';
}
