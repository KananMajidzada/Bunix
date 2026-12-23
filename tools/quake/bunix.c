#include <dev.h>

#include "quakedef.h"
#include "quakegeneric.h"

#define FILES 10
#define MEMORY (16 * 1024 * 1024)
#define STACK (1024 * 1024)
#define WHEEL 0x18

static struct {
	char path[256];
	int used;
	uint64_t at;
} files[FILES];

static struct {
	int key;
	int down;
} queue[64];
static unsigned int head, tail;

static uint32_t palette[256];
static uint32_t width, height, *pixels;
static uint64_t surface;
static int look_x, look_y;

qboolean isDedicated;

static const unsigned char keymap[128] = {
	[0x01] = K_ESCAPE, '1', '2', '3', '4', '5', '6', '7', '8', '9', '0',
	'-', '=', K_BACKSPACE, K_TAB, 'q', 'w', 'e', 'r', 't', 'y', 'u', 'i',
	'o', 'p', '[', ']', K_ENTER, K_CTRL, 'a', 's', 'd', 'f', 'g', 'h', 'j',
	'k', 'l', ';', '\'', '`', K_SHIFT, '\\', 'z', 'x', 'c', 'v', 'b', 'n',
	'm', ',', '.', '/', K_SHIFT, '*', K_ALT, K_SPACE,
	[0x3B] = K_F1, K_F2, K_F3, K_F4, K_F5, K_F6, K_F7, K_F8, K_F9, K_F10,
	[0x47] = K_HOME, K_UPARROW, K_PGUP, '-', K_LEFTARROW, '5',
	K_RIGHTARROW, '+', K_END, K_DOWNARROW, K_PGDN, K_INS, K_DEL,
	[0x57] = K_F11, K_F12,
};

static int slot(const char *path)
{
	for (int i = 1; i < FILES; i++) {
		if (files[i].used)
			continue;
		if (strlen(path) >= sizeof files[i].path)
			Sys_Error("%s: the name is too long", path);
		strcpy(files[i].path, path);
		files[i].used = 1;
		files[i].at = 0;
		return i;
	}
	Sys_Error("out of file handles");
	return -1;
}

int Sys_FileOpenRead(char *path, int *hndl)
{
	struct bunix_stat st;

	if (!bunix_stat(path, &st) || st.mode) {
		*hndl = -1;
		return -1;
	}
	*hndl = slot(path);
	return (int)st.size;
}

int Sys_FileOpenWrite(char *path)
{
	if (bunix_writefile(path, "", 0) < 0)
		Sys_Error("cannot write %s", path);
	return slot(path);
}

void Sys_FileClose(int handle)
{
	files[handle].used = 0;
}

void Sys_FileSeek(int handle, int position)
{
	files[handle].at = position;
}

int Sys_FileRead(int handle, void *dest, int count)
{
	int done = 0;

	while (done < count) {
		ssize_t n = bunix_readat(files[handle].path, files[handle].at,
			(char *)dest + done, count - done);
		if (n <= 0)
			break;
		done += n;
		files[handle].at += n;
	}
	return done;
}

int Sys_FileWrite(int handle, void *data, int count)
{
	ssize_t n = bunix_writeat(files[handle].path, files[handle].at, data,
		count);

	if (n > 0)
		files[handle].at += n;
	return (int)n;
}

int Sys_FileTime(char *path)
{
	struct bunix_stat st;

	return bunix_stat(path, &st) ? 1 : -1;
}

void Sys_mkdir(char *path)
{
	bunix_create(path, 1);
}

void Sys_Error(char *error, ...)
{
	va_list ap;

	fprintf(stderr, "quake: ");
	va_start(ap, error);
	vfprintf(stderr, error, ap);
	va_end(ap);
	fprintf(stderr, "\n");
	exit(1);
}

void Sys_Printf(char *fmt, ...)
{
	(void)fmt;
}

void Sys_Quit(void)
{
	Host_Shutdown();
	exit(0);
}

double Sys_FloatTime(void)
{
	return bunix_millis() / 1000.0;
}

char *Sys_ConsoleInput(void)
{
	return NULL;
}

void Sys_HighFPPrecision(void)
{
}

void Sys_LowFPPrecision(void)
{
}

void Sys_Sleep(void)
{
	bunix_sleep_ms(1, NULL);
}

static void push(int key, int down)
{
	if (key && head - tail < 64) {
		queue[head % 64].key = key;
		queue[head++ % 64].down = down;
	}
}

static void input(void)
{
	static int buttons, grabbed;
	int playing = key_dest == key_game && cls.state == ca_connected
		&& !cls.demoplayback;
	unsigned char mouse[8];
	uint64_t ev;

	if (playing != grabbed) {
		bunix_win_grab(playing);
		grabbed = playing;
	}
	while (bunix_kbd_event(&ev))
		push(keymap[ev & 0x7F], !(ev & BUNIX_KEY_UP));
	while (bunix_readfile("/dev/winmouse", mouse, 8) == 8) {
		int now = mouse[4], changed = now ^ buttons;

		if (mouse[5]) {
			look_x += (short)(mouse[0] | mouse[1] << 8);
			look_y += (short)(mouse[2] | mouse[3] << 8);
		}
		if (now & WHEEL)
			continue;
		for (int i = 0; i < 3; i++)
			if (changed & 1 << i)
				push(K_MOUSE1 + i, now >> i & 1);
		buttons = now;
	}
}

void Sys_SendKeyEvents(void)
{
	input();
	while (tail != head) {
		int i = tail++ % 64;

		Key_Event(queue[i].key, queue[i].down);
	}
}

void QG_Init(void)
{
}

void QG_Quit(void)
{
}

int QG_GetKey(int *down, int *key)
{
	(void)down, (void)key;
	return 0;
}

void QG_GetMouseMove(int *x, int *y)
{
	*x = look_x;
	*y = look_y;
	look_x = look_y = 0;
}

void QG_GetJoyAxes(float *axes)
{
	for (int i = 0; i < QUAKEGENERIC_JOY_MAX_AXES; i++)
		axes[i] = 0;
}

void QG_SetPalette(unsigned char rgb[768])
{
	for (int i = 0; i < 256; i++)
		palette[i] = rgb[i * 3] << 16 | rgb[i * 3 + 1] << 8 | rgb[i * 3 + 2];
}

void QG_DrawFrame(void *frame)
{
	const unsigned char *from = frame;

	bunix_win_dims(&width, &height);
	for (uint32_t y = 0; y < height; y++) {
		const unsigned char *row = from
			+ y * QUAKEGENERIC_RES_Y / height * QUAKEGENERIC_RES_X;
		uint32_t *to = pixels + (size_t)y * width;
		uint32_t step = (QUAKEGENERIC_RES_X << 16) / width, at = 0;

		for (uint32_t x = 0; x < width; x++, at += step)
			to[x] = palette[row[at >> 16]];
	}
	bunix_flip(surface);
}

static void play(void)
{
	static quakeparms_t parms;
	double last;

	if (bunix_win_map("quake", &width, &height, &pixels, &surface) != 0
			|| !pixels) {
		fprintf(stderr, "quake: no desktop, start one with wm\n");
		exit(1);
	}
	parms.memsize = MEMORY;
	parms.membase = malloc(MEMORY);
	if (!parms.membase) {
		fprintf(stderr, "quake: out of memory\n");
		exit(1);
	}
	parms.basedir = "/mnt/apps";
	parms.argc = com_argc;
	parms.argv = com_argv;
	Host_Init(&parms);
	last = Sys_FloatTime();
	for (;;) {
		double now = Sys_FloatTime();

		if (now - last < 0.014) {
			Sys_Sleep();
			continue;
		}
		Host_Frame(now - last);
		last = now;
	}
}

int main(int argc, char **argv)
{
	static unsigned char stack[STACK] __attribute__((aligned(16)));

	COM_InitArgv(argc, argv);
	__asm__ volatile("mov %0, %%rsp\n\tcall *%1"
		: : "r"(stack + STACK), "r"(play) : "memory");
	__builtin_unreachable();
}
