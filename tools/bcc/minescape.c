// minescape - a tiny block world for Bunix.
//
// This is a small first-person block game: a fixed 32 by 32 world, a raycaster
// that draws the block face in front of you, and just enough tools to carve and
// build with four kinds of block. It is deliberately small: no textures, no
// saved world and no generated chunks. The window, keyboard, pointer, clock and
// framebuffer are the same file-based interfaces DOOM uses.
//
// Keys: arrows or WASD move and turn, 1-4 pick a block, Space mines the block
// ahead, Enter places one, mouse looks around, left/right buttons mine/place,
// Escape quits.

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <dev.h>

#define MW 32
#define MH 32
#define F 1024
#define STEP 4096
#define MAXSTEP 256

static const short SIN[256] = {
       0,    25,    50,    75,   100,   125,   150,   175,   200,   224,   249,   273,   297,   321,   345,   369,
     392,   415,   438,   460,   483,   505,   526,   548,   569,   590,   610,   630,   650,   669,   688,   706,
     724,   742,   759,   775,   792,   807,   822,   837,   851,   865,   878,   891,   903,   915,   926,   936,
     946,   955,   964,   972,   980,   987,   993,   999,  1004,  1009,  1013,  1016,  1019,  1021,  1023,  1024,
    1024,  1024,  1023,  1021,  1019,  1016,  1013,  1009,  1004,   999,   993,   987,   980,   972,   964,   955,
     946,   936,   926,   915,   903,   891,   878,   865,   851,   837,   822,   807,   792,   775,   759,   742,
     724,   706,   688,   669,   650,   630,   610,   590,   569,   548,   526,   505,   483,   460,   438,   415,
     392,   369,   345,   321,   297,   273,   249,   224,   200,   175,   150,   125,   100,    75,    50,    25,
       0,   -25,   -50,   -75,  -100,  -125,  -150,  -175,  -200,  -224,  -249,  -273,  -297,  -321,  -345,  -369,
    -392,  -415,  -438,  -460,  -483,  -505,  -526,  -548,  -569,  -590,  -610,  -630,  -650,  -669,  -688,  -706,
    -724,  -742,  -759,  -775,  -792,  -807,  -822,  -837,  -851,  -865,  -878,  -891,  -903,  -915,  -926,  -936,
    -946,  -955,  -964,  -972,  -980,  -987,  -993,  -999, -1004, -1009, -1013, -1016, -1019, -1021, -1023, -1024,
   -1024, -1024, -1023, -1021, -1019, -1016, -1013, -1009, -1004,  -999,  -993,  -987,  -980,  -972,  -964,  -955,
    -946,  -936,  -926,  -915,  -903,  -891,  -878,  -865,  -851,  -837,  -822,  -807,  -792,  -775,  -759,  -742,
    -724,  -706,  -688,  -669,  -650,  -630,  -610,  -590,  -569,  -548,  -526,  -505,  -483,  -460,  -438,  -415,
    -392,  -369,  -345,  -321,  -297,  -273,  -249,  -224,  -200,  -175,  -150,  -125,  -100,   -75,   -50,   -25,
};

static const short COS[256] = {
    1024,  1024,  1023,  1021,  1019,  1016,  1013,  1009,  1004,   999,   993,   987,   980,   972,   964,   955,
     946,   936,   926,   915,   903,   891,   878,   865,   851,   837,   822,   807,   792,   775,   759,   742,
     724,   706,   688,   669,   650,   630,   610,   590,   569,   548,   526,   505,   483,   460,   438,   415,
     392,   369,   345,   321,   297,   273,   249,   224,   200,   175,   150,   125,   100,    75,    50,    25,
       0,   -25,   -50,   -75,  -100,  -125,  -150,  -175,  -200,  -224,  -249,  -273,  -297,  -321,  -345,  -369,
    -392,  -415,  -438,  -460,  -483,  -505,  -526,  -548,  -569,  -590,  -610,  -630,  -650,  -669,  -688,  -706,
    -724,  -742,  -759,  -775,  -792,  -807,  -822,  -837,  -851,  -865,  -878,  -891,  -903,  -915,  -926,  -936,
    -946,  -955,  -964,  -972,  -980,  -987,  -993,  -999, -1004, -1009, -1013, -1016, -1019, -1021, -1023, -1024,
   -1024, -1024, -1023, -1021, -1019, -1016, -1013, -1009, -1004,  -999,  -993,  -987,  -980,  -972,  -964,  -955,
    -946,  -936,  -926,  -915,  -903,  -891,  -878,  -865,  -851,  -837,  -822,  -807,  -792,  -775,  -759,  -742,
    -724,  -706,  -688,  -669,  -650,  -630,  -610,  -590,  -569,  -548,  -526,  -505,  -483,  -460,  -438,  -415,
    -392,  -369,  -345,  -321,  -297,  -273,  -249,  -224,  -200,  -175,  -150,  -125,  -100,   -75,   -50,   -25,
       0,    25,    50,    75,   100,   125,   150,   175,   200,   224,   249,   273,   297,   321,   345,   369,
     392,   415,   438,   460,   483,   505,   526,   548,   569,   590,   610,   630,   650,   669,   688,   706,
     724,   742,   759,   775,   792,   807,   822,   837,   851,   865,   878,   891,   903,   915,   926,   936,
     946,   955,   964,   972,   980,   987,   993,   999,  1004,  1009,  1013,  1016,  1019,  1021,  1023,  1024,
};

static const unsigned char DIGIT[10][5] = {
    {0x7,0x5,0x5,0x5,0x7}, {0x2,0x6,0x2,0x2,0x7},
    {0x7,0x1,0x7,0x4,0x7}, {0x7,0x1,0x3,0x1,0x7},
    {0x5,0x5,0x7,0x1,0x1}, {0x7,0x4,0x6,0x1,0x7},
    {0x7,0x4,0x7,0x5,0x7}, {0x7,0x1,0x2,0x2,0x2},
    {0x7,0x5,0x7,0x5,0x7}, {0x7,0x5,0x7,0x1,0x7},
};

static const uint32_t BLOCK_COLOR[5] = {
    0x000000, 0x4A9B46, 0x8A5A36, 0x848C94, 0xC08A4A,
};

static unsigned char world[MH][MW];
static unsigned char down[128];
static uint32_t *pic;
static uint32_t *saved;
static uint64_t surface;
static size_t fbbytes;
static uint32_t w, h;

static int posx, posy;       // 16.16 world coordinates
static int angle;            // one of the 256 table entries
static int selected = 1;
static int prevbtn;
static int running = 1;

static int imin(int a, int b) { return a < b ? a : b; }
static int imax(int a, int b) { return a > b ? a : b; }

static unsigned int hash2(int x, int y) {
    unsigned int v = (unsigned int)x * 374761393u +
                     (unsigned int)y * 668265263u;
    v = (v ^ (v >> 13)) * 1274126177u;
    return v ^ (v >> 16);
}

static void make_world(void) {
    int x, y;
    for (y = 0; y < MH; y++) {
        for (x = 0; x < MW; x++) {
            unsigned int v = hash2(x, y);
            world[y][x] = (unsigned char)(1 + (v % 3));
        };
    };
    // A room to start in, with corridors so there is somewhere to walk.
    for (y = 13; y <= 19; y++) {
        for (x = 13; x <= 19; x++) {
            world[y][x] = 0;
        };
    };
    for (x = 2; x < MW - 2; x++) {
        world[16][x] = 0;
        world[17][x] = 0;
    };
    for (y = 2; y < MH - 2; y++) {
        world[y][16] = 0;
        world[y][17] = 0;
    };
    world[14][14] = 3;
    world[18][18] = 3;
    posx = (16 << 16) + 32768;
    posy = (16 << 16) + 32768;
    angle = 32;
}

static int solid_at(int fx, int fy) {
    int x = fx >> 16, y = fy >> 16;
    if (x < 0 || y < 0 || x >= MW || y >= MH) return 1;
    return world[y][x] != 0;
}

static void walk(int forward, int strafe, int turn) {
    int dx = SIN[angle & 255], dy = COS[angle & 255];
    int sx = -dy, sy = dx;
    int vx = (dx * forward + sx * strafe) / F;
    int vy = (dy * forward + sy * strafe) / F;
    int nx, ny;

    angle = (angle + turn) & 255;
    if (vx == 0 && vy == 0) return;
    nx = posx + vx * 3;
    ny = posy + vy * 3;
    if (!solid_at(nx + (vx > 0 ? 8192 : -8192), posy)) posx = nx;
    if (!solid_at(posx, ny + (vy > 0 ? 8192 : -8192))) posy = ny;
}

static void cast(int rx, int ry, int *hx, int *hy, int *hd,
                 int *hv, int *frac) {
    int x = posx, y = posy;
    int i;
    *hx = -1;
    *hy = -1;
    *hd = MAXSTEP * STEP;
    *hv = 0;
    *frac = 0;
    for (i = 0; i < MAXSTEP; i++) {
        int cx = x >> 16, cy = y >> 16;
        if (cx < 0 || cy < 0 || cx >= MW || cy >= MH) {
            *hv = 3;
            break;
        };
        if (world[cy][cx] != 0) {
            *hx = cx;
            *hy = cy;
            *hd = i * STEP;
            *hv = world[cy][cx];
            *frac = (int)(((unsigned int)x ^ (unsigned int)y) & 15u);
            return;
        };
        x += (rx * STEP) / F;
        y += (ry * STEP) / F;
    };
}

static void mine(void) {
    int hx, hy, hd, hv, fr;
    cast(SIN[angle & 255], COS[angle & 255],
         &hx, &hy, &hd, &hv, &fr);
    if (hx >= 0 && (hd >> 16) <= 5 && world[hy][hx]) {
        world[hy][hx] = 0;
        printf("minescape: mined block %d at %d,%d\n", hv, hx, hy);
    };
}

static void place(void) {
    int dx = SIN[angle & 255], dy = COS[angle & 255];
    int fx = posx + (dx * 32768) / F;
    int fy = posy + (dy * 32768) / F;
    int x = fx >> 16, y = fy >> 16;
    if (x >= 0 && y >= 0 && x < MW && y < MH && world[y][x] == 0) {
        world[y][x] = (unsigned char)selected;
        printf("minescape: placed block %d at %d,%d\n", selected, x, y);
    };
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

static uint32_t shaded(int v, int dist, int frac) {
    uint32_t base = BLOCK_COLOR[v & 3];
    int shade = 255 - dist * 13;
    int r, g, b;
    if (frac & 1) shade -= 22;
    shade = imax(shade, 65);
    if (shade > 255) shade = 255;
    r = (int)((base >> 16) & 0xFF) * shade / 255;
    g = (int)((base >> 8) & 0xFF) * shade / 255;
    b = (int)(base & 0xFF) * shade / 255;
    return ((uint32_t)r << 16) | ((uint32_t)g << 8) | (uint32_t)b;
}

static void draw_num(int value, int x, int y, uint32_t c) {
    int d = value % 10, row, col;
    for (row = 0; row < 5; row++) {
        for (col = 0; col < 3; col++) {
            if (DIGIT[d][row] & (1u << (2 - col))) {
                fill_rect(x + col, y + row, 1, 1, c);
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

static void draw(void) {
    int dx = SIN[angle & 255], dy = COS[angle & 255];
    int px = -dy * 2 / 3, py = dx * 2 / 3;
    int xstep = (int)w >= 480 ? 2 : 3;
    int x, y0, y1, mid = (int)h / 2;
    int hx, hy, hd, hv, fr;

    fill_rect(0, 0, (int)w, mid, 0x6A8CB0);
    fill_rect(0, mid, (int)w, (int)h - mid, 0x5A402C);
    fill_rect(0, mid - 1, (int)w, 2, 0x4C6884);

    for (x = 0; x < (int)w; x += xstep) {
        int cam = (2 * x * F) / (int)w - F;
        int rx = dx + (px * cam) / F;
        int ry = dy + (py * cam) / F;
        int cells, height, top, bottom;
        uint32_t c;
        cast(rx, ry, &hx, &hy, &hd, &hv, &fr);
        cells = hd >> 16;
        if (hx < 0) {
            c = 0x6A8CB0;
            height = 1;
        } else {
            height = (hv * (int)h * 2) / (cells + 2);
            height = imin(height, (int)h * 2);
            c = shaded(hv, cells, fr);
        };
        top = mid - height / 2;
        bottom = top + height;
        if (top < 0) top = 0;
        if (bottom > (int)h) bottom = (int)h;
        if (bottom > top) fill_rect(x, top, xstep, bottom - top, c);

        // A dark band at the foot of each wall makes the block edge readable.
        if (hx >= 0 && bottom < (int)h && height < (int)h) {
            fill_rect(x, bottom - 1, xstep, 2, 0x202028);
        };
    };

    // Crosshair and hotbar: four blocks, the chosen one outlined in white.
    fill_rect((int)w / 2 - 7, mid, 14, 1, 0xFFFFFF);
    fill_rect((int)w / 2, mid - 7, 1, 14, 0xFFFFFF);
    {
        int bx = (int)w / 2 - 82, by = (int)h - 54;
        int i;
        for (i = 0; i < 4; i++) {
            uint32_t c = BLOCK_COLOR[i + 1];
            int x = bx + i * 42;
            fill_rect(x - 2, by - 2, 38, 38, 0x101018);
            fill_rect(x, by, 34, 34, c);
            fill_rect(x, by, 34, 2, 0xFFFFFF);
            draw_num(i + 1, x + 2, by + 26, 0xFFFFFF);
            if (selected == i + 1) {
                fill_rect(x - 2, by - 2, 38, 2, 0xFFFFFF);
                fill_rect(x - 2, by + 34, 38, 2, 0xFFFFFF);
                fill_rect(x - 2, by - 2, 2, 38, 0xFFFFFF);
                fill_rect(x + 34, by - 2, 2, 38, 0xFFFFFF);
            };
        };
    };
    present();
}

static void input(void) {
    uint64_t ev;
    while (bunix_kbd_event(&ev)) {
        int code = (int)(ev & 0x7f);
        int pressed = (ev & BUNIX_KEY_UP) == 0;
        if (code < 128) down[code] = (unsigned char)(pressed ? 1 : 0);
        if (!pressed) continue;
        if (code == 0x01) {           // Escape
            running = 0;
        } else if (code == 0x39) {    // Space
            mine();
        } else if (code == 0x1c) {    // Enter
            place();
        } else if (code >= 0x02 && code <= 0x05) {
            selected = code - 1;
        };
    };
    while (bunix_mouse_event(&ev)) {
        int dx = (int)(short)(ev & 0xffff);
        int buttons = (int)((ev >> 32) & 7);
        angle = (angle + dx / 3) & 255;
        if ((buttons & 1) && !(prevbtn & 1)) mine();
        if ((buttons & 2) && !(prevbtn & 2)) place();
        prevbtn = buttons;
    };
}

int main(void) {
    uint32_t fw = 0, fh = 0;
    uint32_t *mapped = 0;
    uint64_t last;

    if (bunix_fb_dims(&fw, &fh) != 0) {
        printf("minescape: no framebuffer\n");
        return 1;
    };
    if (bunix_win_map("minescape", &w, &h, &mapped, &surface) != 0) {
        w = fw;
        h = fh;
    };
    if (w < 240 || h < 160) {
        printf("minescape: window %ux%u is too small\n", w, h);
        return 1;
    };
    printf("minescape: window %ux%u surface %lu\n", w, h,
           (unsigned long)surface);

    fbbytes = (size_t)w * h * 4;
    if (mapped != 0) {
        pic = mapped;
    } else {
        pic = (uint32_t *)malloc(fbbytes);
        saved = (uint32_t *)malloc(fbbytes);
        if (pic == 0 || saved == 0) {
            printf("minescape: out of memory\n");
            return 1;
        };
        bunix_fb_read(0, saved, fbbytes);
    };

    make_world();
    last = bunix_millis();
    while (running) {
        int forward = 0, strafe = 0, turn = 0;
        input();
        if (down[0x48] || down[0x11]) forward += 1024;  // up or W
        if (down[0x50] || down[0x1f]) forward -= 1024;  // down or S
        if (down[0x20]) strafe += 1024;                 // D
        if (down[0x1e]) strafe -= 1024;                 // A
        if (down[0x4d] || down[0x12]) turn += 2;        // right or E
        if (down[0x4b] || down[0x10]) turn -= 2;        // left or Q
        walk(forward, strafe, turn);
        draw();
        while (bunix_millis() - last < 33) bunix_yield();
        last = bunix_millis();
    };
    if (saved != 0) {
        bunix_fb_write(0, saved, fbbytes);
        free(saved);
        free(pic);
    };
    printf("minescape: bye\n");
    return 0;
}
