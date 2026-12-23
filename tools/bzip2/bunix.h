#include <sys/stat.h>

struct utimbuf {
	time_t actime;
	time_t modtime;
};

#define lstat stat
#define utime(path, t) ((void)(t), 0)
#define fchmod(fd, mode) 0
#define fchown(fd, uid, gid) 0
