#include <stdio.h>
#include <dev.h>

#define LUA_PATH_DEFAULT "./?.lua;./?/init.lua;/mnt/apps/lua/?.lua"
#define LUA_CPATH_DEFAULT ""
#define LUA_TMPNAMBUFSIZE 32

#define lua_getlocaledecpoint() '.'
#define lua_tmpnam(b, e) \
	((e) = sprintf(b, "/tmp/lua_%lx", (unsigned long)bunix_millis()) < 0)

#define freopen(path, mode, f) (fclose(f), fopen(path, mode))
#define tmpfile() ((FILE *)NULL)
