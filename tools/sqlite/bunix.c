#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <syscalls.h>

#include "sqlite3.h"

struct file {
	sqlite3_file base;
	int drop;
	char path[256];
};

static int f_size(sqlite3_file *base, sqlite3_int64 *size)
{
	struct bunix_stat st;

	if (!bunix_stat(((struct file *)base)->path, &st))
		return SQLITE_IOERR_FSTAT;
	*size = st.size;
	return SQLITE_OK;
}

static int f_close(sqlite3_file *base)
{
	struct file *f = (struct file *)base;

	if (f->drop)
		bunix_remove(f->path);
	return SQLITE_OK;
}

static int f_read(sqlite3_file *base, void *buf, int n, sqlite3_int64 off)
{
	int at = 0;

	while (at < n) {
		ssize_t got = bunix_readat(((struct file *)base)->path, off + at,
			(char *)buf + at, n - at);
		if (got <= 0) {
			memset((char *)buf + at, 0, n - at);
			return SQLITE_IOERR_SHORT_READ;
		}
		at += got;
	}
	return SQLITE_OK;
}

static int f_write(sqlite3_file *base, const void *buf, int n, sqlite3_int64 off)
{
	const char *path = ((struct file *)base)->path;
	static const char zero[4096];
	sqlite3_int64 size;

	if (f_size(base, &size) != SQLITE_OK)
		return SQLITE_IOERR_WRITE;
	while (size < off) {
		int step = off - size < 4096 ? (int)(off - size) : 4096;

		if (bunix_writeat(path, size, zero, step) != step)
			return SQLITE_FULL;
		size += step;
	}
	return bunix_writeat(path, off, buf, n) == n ? SQLITE_OK : SQLITE_FULL;
}

static int f_truncate(sqlite3_file *base, sqlite3_int64 n)
{
	const char *path = ((struct file *)base)->path;
	char *b;
	int rc;

	b = malloc(n ? n : 1);
	if (!b)
		return SQLITE_NOMEM;
	rc = n ? f_read(base, b, n, 0) : SQLITE_OK;
	if (rc == SQLITE_OK && bunix_writefile(path, b, n) != n)
		rc = SQLITE_IOERR_TRUNCATE;
	free(b);
	return rc;
}

static int f_sync(sqlite3_file *base, int flags)
{
	(void)base, (void)flags;
	bunix_sync();
	return SQLITE_OK;
}

static int f_lock(sqlite3_file *base, int level)
{
	(void)base, (void)level;
	return SQLITE_OK;
}

static int f_reserved(sqlite3_file *base, int *out)
{
	(void)base;
	*out = 0;
	return SQLITE_OK;
}

static int f_control(sqlite3_file *base, int op, void *arg)
{
	(void)base, (void)op, (void)arg;
	return SQLITE_NOTFOUND;
}

static int f_sector(sqlite3_file *base)
{
	(void)base;
	return 512;
}

static int f_traits(sqlite3_file *base)
{
	(void)base;
	return 0;
}

static const sqlite3_io_methods methods = {
	1, f_close, f_read, f_write, f_truncate, f_sync, f_size, f_lock, f_lock,
	f_reserved, f_control, f_sector, f_traits,
};

static int v_open(sqlite3_vfs *vfs, const char *name, sqlite3_file *base,
	int flags, int *out)
{
	struct file *f = (struct file *)base;
	struct bunix_stat st;

	(void)vfs;
	f->base.pMethods = NULL;
	if (!name || strlen(name) >= sizeof f->path)
		return SQLITE_CANTOPEN;
	strcpy(f->path, name);
	f->drop = (flags & SQLITE_OPEN_DELETEONCLOSE) != 0;
	if (bunix_stat(name, &st)) {
		if (st.mode)
			return SQLITE_CANTOPEN;
	} else if (!(flags & SQLITE_OPEN_CREATE)
			|| bunix_writefile(name, "", 0) < 0
			|| !bunix_stat(name, &st)) {
		return SQLITE_CANTOPEN;
	}
	if (out)
		*out = flags;
	f->base.pMethods = &methods;
	return SQLITE_OK;
}

static int v_delete(sqlite3_vfs *vfs, const char *name, int dirsync)
{
	struct bunix_stat st;

	(void)vfs;
	bunix_remove(name);
	if (dirsync)
		bunix_sync();
	return bunix_stat(name, &st) ? SQLITE_IOERR_DELETE : SQLITE_OK;
}

static int v_access(sqlite3_vfs *vfs, const char *name, int flags, int *out)
{
	struct bunix_stat st;

	(void)vfs;
	*out = bunix_stat(name, &st)
		&& (flags != SQLITE_ACCESS_EXISTS || st.size > 0);
	return SQLITE_OK;
}

static int v_full(sqlite3_vfs *vfs, const char *name, int n, char *out)
{
	(void)vfs;
	sqlite3_snprintf(n, out, "%s", name);
	return SQLITE_OK;
}

static int v_random(sqlite3_vfs *vfs, int n, char *out)
{
	(void)vfs;
	ssize_t got = bunix_readfile("/dev/random", out, n);
	return got > 0 ? (int)got : 0;
}

static int v_sleep(sqlite3_vfs *vfs, int us)
{
	(void)vfs;
	bunix_sleep_ms((us + 999) / 1000, NULL);
	return us;
}

static int v_time(sqlite3_vfs *vfs, sqlite3_int64 *out)
{
	(void)vfs;
	*out = ((sqlite3_int64)time(NULL) + 210866760000LL) * 1000;
	return SQLITE_OK;
}

static int v_now(sqlite3_vfs *vfs, double *out)
{
	sqlite3_int64 ms;

	v_time(vfs, &ms);
	*out = ms / 86400000.0;
	return SQLITE_OK;
}

static int v_error(sqlite3_vfs *vfs, int n, char *out)
{
	(void)vfs, (void)n, (void)out;
	return 0;
}

int sqlite3_os_init(void)
{
	static sqlite3_vfs vfs = {
		.iVersion = 2, .szOsFile = sizeof(struct file), .mxPathname = 255,
		.zName = "bunix", .xOpen = v_open, .xDelete = v_delete,
		.xAccess = v_access, .xFullPathname = v_full,
		.xRandomness = v_random, .xSleep = v_sleep, .xCurrentTime = v_now,
		.xGetLastError = v_error, .xCurrentTimeInt64 = v_time,
	};

	return sqlite3_vfs_register(&vfs, 1);
}

int sqlite3_os_end(void)
{
	return SQLITE_OK;
}

static int row(void *arg, int n, char **v, char **names)
{
	(void)arg, (void)names;
	for (int i = 0; i < n; i++)
		printf("%s%s", i ? "|" : "", v[i] ? v[i] : "");
	puts("");
	return 0;
}

static int run(sqlite3 *db, const char *sql)
{
	char *err = NULL;
	int rc = sqlite3_exec(db, sql, row, NULL, &err);

	if (rc != SQLITE_OK)
		fprintf(stderr, "error: %s\n", err ? err : sqlite3_errmsg(db));
	sqlite3_free(err);
	return rc;
}

static int command(sqlite3 *db, const char *line)
{
	if (strncmp(line, ".tables", 7) == 0)
		run(db, "select name from sqlite_schema where type in "
			"('table','view') and name not like 'sqlite_%' order by 1");
	else if (strncmp(line, ".schema", 7) == 0)
		run(db, "select sql || ';' from sqlite_schema where sql is not null");
	else if (strncmp(line, ".quit", 5) == 0 || strncmp(line, ".exit", 5) == 0)
		return 0;
	else
		puts(".tables   list the tables\n.schema   show how they were made\n"
			".quit     leave\nAnything else is SQL and ends with a semicolon.");
	return 1;
}

static void repl(sqlite3 *db)
{
	char line[1024];
	char *sql = NULL;
	size_t n = 0;

	printf("SQLite %s\nType .help for help, .quit to leave.\n",
		sqlite3_libversion());
	for (;;) {
		printf(n ? "   ...> " : "sqlite> ");
		fflush(stdout);
		if (!fgets(line, sizeof line, stdin))
			break;
		if (!n && line[0] == '.') {
			if (!command(db, line))
				break;
			continue;
		}
		size_t k = strlen(line);
		char *more = realloc(sql, n + k + 1);
		if (!more) {
			fprintf(stderr, "error: out of memory\n");
			break;
		}
		sql = more;
		memcpy(sql + n, line, k + 1);
		n += k;
		if (strspn(sql, " \t\r\n") == n) {
			n = 0;
		} else if (sqlite3_complete(sql)) {
			run(db, sql);
			n = 0;
		}
	}
	free(sql);
}

int main(int argc, char **argv)
{
	sqlite3 *db;
	int rc = 0;

	if (sqlite3_open(argc > 1 ? argv[1] : ":memory:", &db) != SQLITE_OK) {
		fprintf(stderr, "sqlite: %s\n", sqlite3_errmsg(db));
		return 1;
	}
	if (argc > 2) {
		char sql[1024] = "";

		for (int i = 2; i < argc; i++) {
			if (strlen(sql) + strlen(argv[i]) + 2 > sizeof sql) {
				fprintf(stderr, "sqlite: the command is too long\n");
				return 1;
			}
			strcat(strcat(sql, argv[i]), " ");
		}
		rc = run(db, sql) != SQLITE_OK;
	} else {
		repl(db);
	}
	sqlite3_close(db);
	return rc;
}
