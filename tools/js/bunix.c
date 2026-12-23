#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <syscalls.h>

#include "duktape.h"

static duk_ret_t print(duk_context *js)
{
	duk_push_string(js, " ");
	duk_insert(js, 0);
	duk_join(js, duk_get_top(js) - 1);
	puts(duk_safe_to_string(js, -1));
	return 0;
}

static duk_ret_t read_file(duk_context *js)
{
	const char *path = duk_require_string(js, 0);
	struct bunix_stat st;
	char *text;

	if (!bunix_stat(path, &st) || st.mode)
		return duk_error(js, DUK_ERR_ERROR, "cannot read %s", path);
	text = duk_push_fixed_buffer(js, st.size);
	if (st.size && bunix_readfile(path, text, st.size) != (ssize_t)st.size)
		return duk_error(js, DUK_ERR_ERROR, "cannot read %s", path);
	duk_buffer_to_string(js, -1);
	return 1;
}

static duk_ret_t write_file(duk_context *js)
{
	const char *path = duk_require_string(js, 0);
	duk_size_t n;
	const char *text = duk_to_lstring(js, 1, &n);

	if (bunix_writefile(path, text, n) != (ssize_t)n)
		return duk_error(js, DUK_ERR_ERROR, "cannot write %s", path);
	return 0;
}

static void fatal(void *data, const char *why)
{
	(void)data;
	fprintf(stderr, "js: %s\n", why ? why : "fatal error");
	exit(1);
}

static int run(duk_context *js, const char *name, int show)
{
	int bad;

	duk_push_string(js, name);
	bad = duk_pcompile(js, DUK_COMPILE_EVAL) || duk_pcall(js, 0);
	if (bad)
		fprintf(stderr, "%s\n", duk_safe_to_stacktrace(js, -1));
	else if (show && !duk_is_undefined(js, -1))
		puts(duk_safe_to_string(js, -1));
	duk_pop(js);
	return bad;
}

static void repl(duk_context *js)
{
	char line[1024];

	puts("Duktape JavaScript. Type quit to leave.");
	for (;;) {
		printf("js> ");
		fflush(stdout);
		if (!fgets(line, sizeof line, stdin) || strcmp(line, "quit\n") == 0)
			break;
		duk_push_string(js, line);
		run(js, "input", 1);
	}
}

int main(int argc, char **argv)
{
	duk_context *js = duk_create_heap(NULL, NULL, NULL, NULL, fatal);
	int bad = 0;

	if (!js) {
		fprintf(stderr, "js: out of memory\n");
		return 1;
	}
	duk_push_c_function(js, print, DUK_VARARGS);
	duk_put_global_string(js, "print");
	duk_push_c_function(js, read_file, 1);
	duk_put_global_string(js, "readFile");
	duk_push_c_function(js, write_file, 2);
	duk_put_global_string(js, "writeFile");
	if (argc > 1) {
		duk_push_array(js);
		for (int i = 2; i < argc; i++) {
			duk_push_string(js, argv[i]);
			duk_put_prop_index(js, -2, i - 2);
		}
		duk_put_global_string(js, "args");
		duk_push_c_function(js, read_file, 1);
		duk_push_string(js, argv[1]);
		if (duk_pcall(js, 1)) {
			fprintf(stderr, "js: cannot read %s\n", argv[1]);
			bad = 1;
		} else {
			bad = run(js, argv[1], 0);
		}
	} else {
		repl(js);
	}
	duk_destroy_heap(js);
	return bad;
}
