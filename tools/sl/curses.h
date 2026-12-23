#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <syscalls.h>

#define ERR (-1)
#define OK 0
#define TRUE 1
#define FALSE 0

static uint32_t LINES, COLS;
static char *cells;

static inline void initscr(void)
{
	if (bunix_screen(&LINES, &COLS) != 0) {
		LINES = 25;
		COLS = 80;
	}
	LINES--;
	cells = malloc((size_t)LINES * COLS);
	if (!cells)
		exit(1);
	memset(cells, ' ', (size_t)LINES * COLS);
	fputs("\033[2J", stdout);
}

static inline int mvaddch(int y, int x, char c)
{
	if (y < 0 || x < 0 || y >= (int)LINES || x >= (int)COLS)
		return ERR;
	cells[(size_t)y * COLS + x] = c;
	return OK;
}

static inline void refresh(void)
{
	for (uint32_t y = 0; y < LINES; y++) {
		printf("\033[%u;1H", y + 1);
		fwrite(cells + (size_t)y * COLS, 1, COLS - 1, stdout);
	}
	fflush(stdout);
}

static inline void endwin(void)
{
	fputs("\033[2J\033[1;1H", stdout);
	free(cells);
}

#define mvcur(oy, ox, y, x) ((void)0)
#define noecho() ((void)0)
#define curs_set(n) ((void)0)
#define nodelay(w, on) ((void)0)
#define leaveok(w, on) ((void)0)
#define scrollok(w, on) ((void)0)
#define getch() ((void)0)
