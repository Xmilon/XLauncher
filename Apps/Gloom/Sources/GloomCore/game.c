#include "jit.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { MAP = 24, TEXTURE = 64, WALLS = 3, LIGHTS = 8, SPRITE = 16, MAX_ENEMIES = 24 };
#define PLANE 0.95f // half the width of the view at distance 1

// 1-3: walls. E: enemy. A: ammo. H: health. P: player.
static const char *const level[MAP] = {
    "111111111111111111111111", "1P.....1......2.......E1", "1......1..E...2........1", "1......1......2...22...1",
    "1...........A.....22...1", "1......1......2........1", "11.11111......2222.22221", "1......1......1........1",
    "1......1111.111....E...1", "1.E.................H..1", "1......3......3........1", "1......3..E...3333.33331",
    "133.3333......3........1", "1......3......3...E....1", "1......33.33333........1", "1.A..............A.....1",
    "1......2......2........1", "1...E..2......2.....E..1", "1......2..E...222222.221", "122.2222......1........1",
    "1......2......1........1", "1......................1", "1.E..H.2...E..1.....E..1", "111111111111111111111111",
};
typedef struct { float x, y, cooldown, hurt; int health; char kind; } Thing;

static uint32_t textures[WALLS][LIGHTS][TEXTURE][TEXTURE]; // by column: the generated code reads down a column
static Thing things[MAX_ENEMIES * 2];
static int thing_count;
static float px, py, angle, reload, flash, pain, clock_time;
static GloomStatus status;

static uint32_t rgb(int r, int g, int b) {
#define CLAMP(v) (uint32_t)((v) < 0 ? 0 : (v) > 255 ? 255 : (v))
    return CLAMP(r) | CLAMP(g) << 8 | CLAMP(b) << 16 | 0xFF000000;
}
static uint32_t shade(uint32_t color, float light) {
    return rgb((color & 255) * light, (color >> 8 & 255) * light, (color >> 16 & 255) * light);
}
static bool solid(float x, float y) {
    int cx = (int)floorf(x), cy = (int)floorf(y);
    return cx < 0 || cy < 0 || cx >= MAP || cy >= MAP || (level[cy][cx] >= '1' && level[cy][cx] <= '3');
}

static void make_textures(void) {
    uint32_t noise = 7;
    for (int x = 0; x < TEXTURE; x++) for (int y = 0; y < TEXTURE; y++) {
        noise = noise * 1103515245 + 12345;
        int grain = (int)(noise >> 16 & 31) - 16;
        int brick_x = (x + (y / 16 % 2) * 16) % 32;
        bool mortar = y % 16 < 2 || brick_x < 2;
        uint32_t colors[WALLS] = {
            mortar ? rgb(60 + grain, 54 + grain, 50 + grain) : rgb(138 + grain, 48 + grain, 36 + grain),
            x % 32 < 2 || y % 32 < 2 ? rgb(30, 36, 40) : y % 32 > 12 && y % 32 < 17 && x % 32 > 6 && x % 32 < 26 ? rgb(60, 220, 130) : rgb(82 + grain, 94 + grain, 102 + grain),
            ((x / 8 + y / 8) % 2 ? rgb(84 + grain, 92 + grain, 58 + grain) : rgb(64 + grain, 74 + grain, 44 + grain)),
        };
        for (int wall = 0; wall < WALLS; wall++) for (int light = 0; light < LIGHTS; light++)
            textures[wall][light][x][y] = shade(colors[wall], (light + 1.5f) / (LIGHTS + 0.5f));
    }
}

void gloom_reset(void) {
    make_textures();
    thing_count = 0;
    status = (GloomStatus){.health = 100, .ammo = 30};
    angle = 0.6f;
    reload = flash = pain = clock_time = 0;
    for (int y = 0; y < MAP; y++) for (int x = 0; x < MAP; x++) {
        char cell = level[y][x];
        if (cell == 'P') { px = x + 0.5f; py = y + 0.5f; }
        if (cell == 'E' || cell == 'A' || cell == 'H')
            things[thing_count++] = (Thing){.x = x + 0.5f, .y = y + 0.5f, .kind = cell, .health = 3};
        status.enemies += cell == 'E';
    }
}

static void move(float *x, float *y, float dx, float dy, float radius) {
    if (!solid(*x + dx + copysignf(radius, dx), *y - radius) && !solid(*x + dx + copysignf(radius, dx), *y + radius)) *x += dx;
    if (!solid(*x - radius, *y + dy + copysignf(radius, dy)) && !solid(*x + radius, *y + dy + copysignf(radius, dy))) *y += dy;
}

static bool visible(float x, float y) {
    float dx = x - px, dy = y - py, distance = hypotf(dx, dy);
    for (float step = 0; step < distance; step += 0.1f) if (solid(px + dx * step / distance, py + dy * step / distance)) return false;
    return true;
}

static void shoot(void) {
    if (reload > 0 || status.ammo <= 0) return;
    status.ammo--;
    reload = 0.45f;
    flash = 0.08f;
    Thing *target = NULL;
    float nearest = 1e9f;
    for (Thing *t = things; t < things + thing_count; t++) {
        if (t->kind != 'E' || t->health <= 0) continue;
        float dx = t->x - px, dy = t->y - py, ahead = dx * cosf(angle) + dy * sinf(angle), side = -dx * sinf(angle) + dy * cosf(angle);
        if (ahead > 0.2f && ahead < nearest && fabsf(side) < 0.35f && visible(t->x, t->y)) { nearest = ahead; target = t; }
    }
    if (!target) return;
    target->hurt = 0.15f;
    target->health -= nearest < 3 ? 2 : 1;
    if (target->health <= 0) status.kills++;
}

static void update(GloomInput input, float seconds) {
    clock_time += seconds;
    reload -= seconds; flash -= seconds; pain -= seconds;
    if (status.dead || status.won) return;
    angle += input.turn * seconds;
    float forward = input.forward * 3.4f * seconds, strafe = input.strafe * 2.8f * seconds;
    move(&px, &py, cosf(angle) * forward - sinf(angle) * strafe, sinf(angle) * forward + cosf(angle) * strafe, 0.22f);
    if (input.fire) shoot();
    for (Thing *t = things; t < things + thing_count; t++) {
        if (t->health <= 0) continue;
        float dx = px - t->x, dy = py - t->y, distance = hypotf(dx, dy);
        if (t->kind != 'E') {
            if (distance > 0.6f || (t->kind == 'H' && status.health >= 100)) continue;
            if (t->kind == 'A') status.ammo += 15; else status.health = status.health > 60 ? 100 : status.health + 40;
            t->health = 0;
            continue;
        }
        t->hurt -= seconds; t->cooldown -= seconds;
        if (distance > 9 || !visible(t->x, t->y)) continue;
        if (distance > 0.9f) move(&t->x, &t->y, dx / distance * 1.5f * seconds, dy / distance * 1.5f * seconds, 0.2f);
        else if (t->cooldown <= 0) { t->cooldown = 0.8f; pain = 0.25f; status.health -= 9; }
    }
    if (status.health <= 0) { status.health = 0; status.dead = true; }
    status.won = status.kills == status.enemies;
}

// 16x16 pictures; each letter is a color, . is see-through.
static const char *const demon[SPRITE] = {
    "..h..........h..", "..hh........hh..", "...hrrrrrrrrh...", "...rrrrrrrrrr...", "..rryyrrrryyrr..", "..rrykrrrrykrr..", "..rrrrrddrrrrr..", "..rrwkwkkwkwrr..",
    "...rrkkkkkkrr...", "..drrrrrrrrrrd..", ".rrdrrrrrrrrdrr.", ".rr.drrrrrrd.rr.", ".ww..rrrrrr..ww.", ".....rr..rr.....", "....drr..rrd....", "....www..www....",
};
static const char *const corpse[SPRITE] = {"", "", "", "", "", "", "", "", "", "", "", "", "....dd...d......", "..drrrddrrrd....", ".drrrrrrrrrrrd..", "dddrrdddrrddddd."};
static const char *const ammo_box[SPRITE] = {"", "", "", "", "", "", "", "", "", "...gggggggggg...", "...gyygyygyyg...", "...gyygyygyyg...", "...gggggggggg...", "...gGGGGGGGGg...", "...gGGGGGGGGg...", "...gggggggggg..."};
static const char *const health_box[SPRITE] = {"", "", "", "", "", "", "", "", "", "...wwwwwwwwww...", "...wwwwRRwwww...", "...wwwwRRwwww...", "...wwRRRRRRww...", "...wwwwRRwwww...", "...wwwwRRwwww...", "...wwwwwwwwww..."};
static uint32_t ink(char letter) {
    switch (letter) {
    case 'h': return rgb(220, 205, 170);
    case 'r': return rgb(176, 44, 38);
    case 'd': return rgb(104, 20, 22);
    case 'y': return rgb(255, 224, 70);
    case 'w': return rgb(238, 234, 224);
    case 'k': return rgb(16, 8, 10);
    case 'g': return rgb(70, 92, 54);
    case 'G': return rgb(52, 70, 40);
    case 'R': return rgb(210, 30, 40);
    default: return 0;
    }
}

static float depth[GLOOM_WIDTH];

static void draw_thing(const Thing *t, uint32_t *pixels) {
    if (t->kind != 'E' && t->health <= 0) return;
    const char *const *picture = t->kind == 'A' ? ammo_box : t->kind == 'H' ? health_box : t->health > 0 ? demon : corpse;
    float dx = t->x - px, dy = t->y - py, ahead = dx * cosf(angle) + dy * sinf(angle), side = -dx * sinf(angle) + dy * cosf(angle);
    if (ahead < 0.25f) return;
    int size = (int)(GLOOM_HEIGHT * 0.85f / ahead), floor_line = GLOOM_HEIGHT / 2 + (int)(GLOOM_HEIGHT / ahead / 2);
    int bob = t->kind == 'E' && t->health > 0 ? (int)(sinf(clock_time * 8 + t->x) * size * 0.02f) : 0;
    int left = (int)((side / ahead / PLANE + 1) * GLOOM_WIDTH / 2) - size / 2, top = floor_line - size + bob;
    float light = fminf(1, 2.6f / ahead + 0.15f);
    for (int x = left < 0 ? 0 : left; x < left + size && x < GLOOM_WIDTH; x++) {
        if (ahead >= depth[x]) continue;
        for (int y = top < 0 ? 0 : top; y < top + size && y < GLOOM_HEIGHT; y++) {
            const char *row = picture[(y - top) * SPRITE / size];
            uint32_t color = *row ? ink(row[(x - left) * SPRITE / size]) : 0;
            if (color) pixels[y * GLOOM_WIDTH + x] = t->hurt > 0 ? 0xFFFFFFFF : shade(color, light);
        }
    }
}

static int farther(const void *a, const void *b) {
    const Thing *l = *(const Thing *const *)a, *r = *(const Thing *const *)b;
    float dl = hypotf(l->x - px, l->y - py), dr = hypotf(r->x - px, r->y - py);
    return dl < dr ? 1 : dl > dr ? -1 : 0;
}

static void rectangle(uint32_t *pixels, int x, int y, int width, int height, uint32_t color) {
    for (int row = y < 0 ? 0 : y; row < y + height && row < GLOOM_HEIGHT; row++)
        for (int column = x; column < x + width; column++) pixels[row * GLOOM_WIDTH + column] = color;
}

static void draw(uint32_t *pixels, bool walking) {
    for (int y = 0; y < GLOOM_HEIGHT; y++) {
        float light = fabsf(y - GLOOM_HEIGHT / 2.0f) / (GLOOM_HEIGHT / 2.0f);
        uint32_t color = y < GLOOM_HEIGHT / 2 ? rgb(34 * light, 30 * light, 44 * light) : rgb(78 * light, 62 * light, 48 * light);
        for (int x = 0; x < GLOOM_WIDTH; x++) pixels[y * GLOOM_WIDTH + x] = color;
    }
    for (int x = 0; x < GLOOM_WIDTH; x++) {
        float camera = (2.0f * x / GLOOM_WIDTH - 1) * PLANE;
        float rx = cosf(angle) - sinf(angle) * camera, ry = sinf(angle) + cosf(angle) * camera;
        int cx = (int)px, cy = (int)py, side = 0;
        float step_x = fabsf(1 / rx), step_y = fabsf(1 / ry);
        float next_x = (rx < 0 ? px - cx : cx + 1 - px) * step_x, next_y = (ry < 0 ? py - cy : cy + 1 - py) * step_y;
        do {
            side = next_x >= next_y;
            if (side) { next_y += step_y; cy += ry < 0 ? -1 : 1; } else { next_x += step_x; cx += rx < 0 ? -1 : 1; }
        } while (!solid(cx + 0.5f, cy + 0.5f));
        float distance = fmaxf(0.05f, side ? next_y - step_y : next_x - step_x), hit = side ? px + distance * rx : py + distance * ry;
        depth[x] = distance;
        int light = (int)(LIGHTS * fminf(1, 2.8f / distance)) - 1 - side;
        light = light < 0 ? 0 : light;
        int index = (int)(GLOOM_HEIGHT / distance) / GLOOM_SCALER_STEP;
        index = index < 1 ? 1 : index > GLOOM_SCALERS ? GLOOM_SCALERS : index;
        const uint32_t *texels = textures[level[cy][cx] - '1'][light][(int)((hit - floorf(hit)) * TEXTURE) & 63];
        gloom_scaler(index)(pixels + gloom_first_row(index * GLOOM_SCALER_STEP) * GLOOM_WIDTH + x, texels);
    }
    const Thing *order[MAX_ENEMIES * 2];
    for (int i = 0; i < thing_count; i++) order[i] = &things[i];
    qsort(order, thing_count, sizeof *order, farther);
    for (int i = 0; i < thing_count; i++) draw_thing(order[i], pixels);

    int sway = walking ? (int)(sinf(clock_time * 9) * 5) : 0, kick = reload > 0.3f ? 10 : 0, gx = GLOOM_WIDTH / 2 + sway, gy = GLOOM_HEIGHT - 74 + kick + abs(sway) / 2;
    if (flash > 0) { rectangle(pixels, gx - 16, gy - 24, 32, 26, rgb(255, 190, 60)); rectangle(pixels, gx - 8, gy - 34, 16, 34, rgb(255, 244, 190)); }
    rectangle(pixels, gx - 11, gy, 10, 80, rgb(66, 68, 74)); rectangle(pixels, gx + 1, gy, 10, 80, rgb(54, 56, 62));
    rectangle(pixels, gx - 9, gy, 6, 4, rgb(12, 12, 14)); rectangle(pixels, gx + 3, gy, 6, 4, rgb(12, 12, 14));
    rectangle(pixels, gx - 17, gy + 40, 34, 40, rgb(104, 66, 36));
    rectangle(pixels, GLOOM_WIDTH / 2 - 1, GLOOM_HEIGHT / 2 - 1, 3, 3, rgb(240, 240, 240));
    if (pain > 0) for (int i = 0; i < GLOOM_WIDTH * GLOOM_HEIGHT; i++) pixels[i] = (pixels[i] & 0xFF0000FF) | (pixels[i] >> 1 & 0x007F7F00) | 0x50;
}

void gloom_frame(GloomInput input, float seconds, uint32_t *pixels) {
    update(input, fminf(seconds, 0.05f));
    draw(pixels, input.forward != 0 || input.strafe != 0);
}
GloomStatus gloom_status(void) { return status; }
