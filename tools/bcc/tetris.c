// tetris - a small falling-block game for Bunix.
//
// It uses the same window and shared surface as every other drawing program:
// ask for a window, draw pixels into it, ring /dev/flip, and poll /dev/kbd for
// key edges. There are no embedded assets and no kernel changes; the blocks,
// board and numbers are all drawn from code.
//
// Keys: left/right move, up or X turns, down moves one row, space drops,
// P pauses, R starts again, Escape quits.

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <dev.h>

#define BW 10
#define BH 20

static uint32_t *pic;
static uint64_t surface;
static uint32_t *saved;
static size_t fbbytes;
static uint32_t w, h;

static unsigned char board[BH][BW];
static unsigned char color[BH][BW];

static const uint32_t PIECE_COLOR[7] = {
    0x2AD2F0, 0xF0D43A, 0xB45CE8, 0xE84848,
    0x40D86C, 0xE8782C, 0x4068E8,
};

// Four points around the origin. Rotation and normalising happen in cells(),
// so every piece uses the same code and the square piece stays square.
static const int BASE[7][8] = {
    {-1, 0,  0, 0,  1, 0,  2, 0},  // I
    { 0, 0,  1, 0,  0, 1,  1, 1},  // O
    { 0, 0,  1, 0, -1, 1,  0, 1},  // S
    {-1, 0,  0, 0,  0, 1,  1, 1},  // Z
    { 0, 0,  1, 0,  2, 0,  1, 1},  // T
    { 0, 0,  1, 0,  2, 0,  2, 1},  // L
    { 0, 0,  1, 0,  2, 0,  0, 1},  // J
};

static const unsigned char DIGIT[10][5] = {
    {0x7,0x5,0x5,0x5,0x7}, {0x2,0x6,0x2,0x2,0x7},
    {0x7,0x1,0x7,0x4,0x7}, {0x7,0x1,0x3,0x1,0x7},
    {0x5,0x5,0x7,0x1,0x1}, {0x7,0x4,0x6,0x1,0x7},
    {0x7,0x4,0x7,0x5,0x7}, {0x7,0x1,0x2,0x2,0x2},
    {0x7,0x5,0x7,0x5,0x7}, {0x7,0x5,0x7,0x1,0x7},
};

static unsigned int rng = 0x1234567u;
static int px, py, ptype, prot;
static int next_type;
static int score, lines, level;
static int paused, over, running;

static int imin(int a, int b) { return a < b ? a : b; }

static unsigned int rand32(void) {
    rng = rng * 1103515245u + 12345u;
    return (rng >> 8) & 0x7fffffffu;
}

static void cells(int type, int rot, int out[8]) {
    int i, j;
    int minx = 99, miny = 99;
    for (i = 0; i < 4; i++) {
        int x = BASE[type][i * 2], y = BASE[type][i * 2 + 1];
        for (j = 0; j < (rot & 3); j++) {
            int nx = -y;
            y = x;
            x = nx;
        };
        out[i * 2] = x;
        out[i * 2 + 1] = y;
        if (x < minx) minx = x;
        if (y < miny) miny = y;
    };
    for (i = 0; i < 4; i++) {
        out[i * 2] -= minx;
        out[i * 2 + 1] -= miny;
    };
}

static int fits(int type, int rot, int x, int y) {
    int c[8];
    int i;
    cells(type, rot, c);
    for (i = 0; i < 4; i++) {
        int cx = x + c[i * 2], cy = y + c[i * 2 + 1];
        if (cx < 0 || cx >= BW || cy >= BH) return 0;
        if (cy >= 0 && board[cy][cx]) return 0;
    };
    return 1;
}

static void put_piece(void) {
    int c[8];
    int i;
    cells(ptype, prot, c);
    for (i = 0; i < 4; i++) {
        int cx = px + c[i * 2], cy = py + c[i * 2 + 1];
        if (cy < 0) {
            over = 1;
            continue;
        };
        if (cy < BH && cx >= 0 && cx < BW) {
            board[cy][cx] = (unsigned char)(ptype + 1);
            color[cy][cx] = PIECE_COLOR[ptype];
        };
    };
}

static void clear_rows(void) {
    int y, x, row;
    int cleared = 0;
    for (y = BH - 1; y >= 0; y--) {
        int full = 1;
        for (x = 0; x < BW; x++) {
            if (!board[y][x]) {
                full = 0;
                break;
            };
        };
        if (!full) continue;
        for (row = y; row > 0; row--) {
            for (x = 0; x < BW; x++) {
                board[row][x] = board[row - 1][x];
                color[row][x] = color[row - 1][x];
            };
        };
        for (x = 0; x < BW; x++) {
            board[0][x] = 0;
            color[0][x] = 0;
        };
        cleared++;
        y++;
    };
    if (cleared) {
        static const int points[5] = {0, 100, 300, 500, 800};
        score += points[cleared] * (level + 1);
        lines += cleared;
        level = lines / 10;
        printf("tetris: %d lines, score %d\n", lines, score);
    };
}

static void spawn(void) {
    ptype = next_type;
    next_type = (int)(rand32() % 7u);
    prot = 0;
    px = 3;
    py = 0;
    if (!fits(ptype, prot, px, py)) over = 1;
}

static void reset_game(void) {
    int x, y;
    for (y = 0; y < BH; y++) {
        for (x = 0; x < BW; x++) {
            board[y][x] = 0;
            color[y][x] = 0;
        };
    };
    score = 0;
    lines = 0;
    level = 0;
    over = 0;
    paused = 0;
    next_type = (int)(rand32() % 7u);
    spawn();
}

static void step(void) {
    if (fits(ptype, prot, px, py + 1)) {
        py++;
        return;
    };
    put_piece();
    clear_rows();
    spawn();
}

static void drop(void) {
    while (fits(ptype, prot, px, py + 1)) py++;
    step();
}

static void fill_rect(int x, int y, int ww, int hh, uint32_t c) {
    int yy, xx;
    for (yy = y; yy < y + hh; yy++) {
        if (yy < 0 || yy >= (int)h) continue;
        for (xx = x; xx < x + ww; xx++) {
            if (xx < 0 || xx >= (int)w) continue;
            pic[(size_t)yy * w + xx] = c;
        };
    };
}

static void draw_block(int x, int y, int size, uint32_t c) {
    fill_rect(x + 1, y + 1, size - 2, size - 2, c);
    fill_rect(x + 1, y + 1, size - 2, 1, 0xFFFFFF);
    fill_rect(x + 1, y + 1, 1, size - 2, 0xFFFFFF);
    fill_rect(x + 2, y + size - 2, size - 2, 1, 0x101018);
}

static void draw_num(int value, int x, int y, int scale, uint32_t c) {
    char tmp[12];
    int n = 0, k, i, row, col;
    if (value == 0) {
        tmp[n++] = '0';
    } else {
        while (value > 0 && n < 11) {
            tmp[n++] = (char)('0' + value % 10);
            value /= 10;
        };
    };
    for (k = 0; k < n; k++) {
        int d = tmp[n - 1 - k] - '0';
        for (row = 0; row < 5; row++) {
            for (col = 0; col < 3; col++) {
                if (DIGIT[d][row] & (1u << (2 - col))) {
                    fill_rect(x + k * 4 * scale + col * scale,
                              y + row * scale, scale, scale, c);
                };
            };
        };
    };
}

static void present(void) {
    if (surface != 0) {
        bunix_flip(surface);
    } else {
        bunix_fb_write(0, pic, fbbytes);
    };
}

static void draw(int cell, int bx, int by, int nx, int ny) {
    int x, y, i, c[8];
    fill_rect(0, 0, (int)w, (int)h, 0x101018);
    fill_rect(bx - 3, by - 3, BW * cell + 6, BH * cell + 6, 0x303050);
    fill_rect(bx, by, BW * cell, BH * cell, 0x08080F);
    for (y = 0; y < BH; y++) {
        for (x = 0; x < BW; x++) {
            if (board[y][x]) {
                draw_block(bx + x * cell, by + y * cell, cell, color[y][x]);
            } else if ((x + y) & 1) {
                fill_rect(bx + x * cell, by + y * cell, 1, 1, 0x181824);
            };
        };
    };

    // A ghost shows where the piece would land, then the live piece is drawn.
    if (!over) {
        int gy = py;
        while (fits(ptype, prot, px, gy + 1)) gy++;
        cells(ptype, prot, c);
        for (i = 0; i < 4; i++) {
            int cx = px + c[i * 2], cy = gy + c[i * 2 + 1];
            if (cy >= 0 && cy < BH && cx >= 0 && cx < BW && !board[cy][cx]) {
                fill_rect(bx + cx * cell, by + cy * cell, cell, cell, 0x242438);
            };
        };
        cells(ptype, prot, c);
        for (i = 0; i < 4; i++) {
            int cx = px + c[i * 2], cy = py + c[i * 2 + 1];
            if (cy >= 0 && cy < BH && cx >= 0 && cx < BW) {
                draw_block(bx + cx * cell, by + cy * cell, cell,
                           PIECE_COLOR[ptype]);
            };
        };
    };

    fill_rect(nx - 10, ny - 10, 4 * cell + 20, 4 * cell + 20, 0x202038);
    cells(next_type, 0, c);
    for (i = 0; i < 4; i++) {
        draw_block(nx + c[i * 2] * cell, ny + c[i * 2 + 1] * cell, cell,
                   PIECE_COLOR[next_type]);
    };
    draw_num(score, nx, ny + 4 * cell + 24, 2, 0xF0F0F0);
    draw_num(lines, nx, ny + 4 * cell + 52, 2, 0x90D0FF);
    if (paused) {
        fill_rect(bx, by + 8 * cell, BW * cell, 2 * cell, 0x000000);
    } else if (over) {
        fill_rect(bx, by + 8 * cell, BW * cell, 3 * cell, 0x400000);
    };
    present();
}

static void input(void) {
    uint64_t ev;
    while (bunix_kbd_event(&ev)) {
        int key;
        if (ev & BUNIX_KEY_UP) continue;
        key = (int)(ev & 0x7f);
        if (key == 0x01) {            // Escape
            running = 0;
        } else if (key == 0x13) {     // R
            reset_game();
        } else if (key == 0x19) {     // P
            paused = !paused;
        } else if (paused || over) {
            continue;
        } else if (key == 0x4b) {     // left
            if (fits(ptype, prot, px - 1, py)) px--;
        } else if (key == 0x4d) {     // right
            if (fits(ptype, prot, px + 1, py)) px++;
        } else if (key == 0x48 || key == 0x2d) {  // up or X
            int r = (prot + 1) & 3;
            if (fits(ptype, r, px, py)) prot = r;
        } else if (key == 0x2c) {     // Z, the other way
            int r = (prot + 3) & 3;
            if (fits(ptype, r, px, py)) prot = r;
        } else if (key == 0x50) {     // down, one row
            if (fits(ptype, prot, px, py + 1)) py++;
        } else if (key == 0x39) {     // space
            drop();
        };
    };
}

int main(void) {
    uint32_t fw = 0, fh = 0;
    uint32_t *mapped = 0;
    int cell, bx, by, nx, ny;
    uint64_t last, wait;

    if (bunix_fb_dims(&fw, &fh) != 0) {
        printf("tetris: no framebuffer\n");
        return 1;
    };
    if (bunix_win_map("tetris", &w, &h, &mapped, &surface) != 0) {
        w = fw;
        h = fh;
    };
    if (w < 300 || h < 220) {
        printf("tetris: window %ux%u is too small\n", w, h);
        return 1;
    };
    printf("tetris: window %ux%u surface %lu\n", w, h,
           (unsigned long)surface);

    fbbytes = (size_t)w * h * 4;
    if (mapped != 0) {
        pic = mapped;
    } else {
        pic = (uint32_t *)malloc(fbbytes);
        saved = (uint32_t *)malloc(fbbytes);
        if (pic == 0 || saved == 0) {
            printf("tetris: out of memory\n");
            return 1;
        };
        bunix_fb_read(0, saved, fbbytes);
    };

    cell = imin((int)((h - 40) / (BH + 2)), (int)((w - 220) / (BW + 2)));
    if (cell > 28) cell = 28;
    if (cell < 4) cell = 4;
    bx = 20;
    by = 20;
    nx = bx + BW * cell + 50;
    ny = by + 40;

    rng ^= (unsigned int)bunix_millis();
    reset_game();
    running = 1;
    last = bunix_millis();
    while (running && !over) {
        input();
        wait = 600u - (uint64_t)(level > 5 ? 5 : level) * 50u;
        if (!paused && bunix_millis() - last >= wait) {
            last = bunix_millis();
            step();
        };
        draw(cell, bx, by, nx, ny);
        bunix_sleepms(16);
    };
    if (over) {
        draw(cell, bx, by, nx, ny);
        bunix_sleepms(1200);
    };
    if (saved != 0) {
        bunix_fb_write(0, saved, fbbytes);
        free(saved);
        free(pic);
    };
    printf("tetris: bye, score %d\n", score);
    return 0;
}
