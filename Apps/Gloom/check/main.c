// Run: bash check/run.sh. Plays the game without a screen and checks the generated arm64 code.
#include "../Sources/GloomCore/jit.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t expected[GLOOM_WIDTH * GLOOM_HEIGHT], actual[GLOOM_WIDTH * GLOOM_HEIGHT], code[GLOOM_HEIGHT * 3 + 1];

// Runs the four instructions the generator uses.
static void emulate(const uint32_t *instruction, uint32_t *pixels, int first, const uint32_t *texels) {
    uint64_t at = (uint64_t)first * 4;
    uint32_t value = 0;
    for (;; instruction++) {
        if (*instruction == 0xD65F03C0) return;
        if ((*instruction & 0xFFC003FF) == 0xB9400022) { uint32_t i = *instruction >> 10 & 0xFFF; assert(i < 64); value = texels[i]; }
        else if (*instruction == 0xB9000002) { assert(at / 4 < GLOOM_WIDTH * GLOOM_HEIGHT); pixels[at / 4] = value; }
        else if ((*instruction & 0xFFC003FF) == 0x91000000) at += *instruction >> 10 & 0xFFF;
        else assert(!"unknown instruction");
    }
}

int main(int argc, char **argv) {
    uint32_t texels[64];
    size_t total = 0;
    for (int i = 0; i < 64; i++) texels[i] = i + 1;
    for (int i = 1; i <= GLOOM_SCALERS; i++) {
        size_t count = gloom_generate(code, i * GLOOM_SCALER_STEP);
        assert(count <= sizeof code / 4);
        total += count;
        memset(expected, 0, sizeof expected); memset(actual, 0, sizeof actual);
        int first = gloom_first_row(i * GLOOM_SCALER_STEP) * GLOOM_WIDTH + 5;
        gloom_scaler(i)(expected + first, texels);
        emulate(code, actual, first, texels);
        assert(!memcmp(expected, actual, sizeof actual));
    }
    assert(total * 4 <= 4 << 20);

    assert(!gloom_start());
    gloom_reset();
    GloomStatus status = gloom_status();
    assert(status.health == 100 && status.enemies > 5 && !status.won);
    srand(1);
    for (int frame = 0; frame < 20000; frame++) { // random play must never leave the map or draw outside the screen
        GloomInput input = {rand() % 3 - 1, rand() % 3 - 1, (rand() % 7 - 3) * 1.0f, rand() % 4 == 0};
        gloom_frame(input, 1 / 60.0f, actual);
        GloomStatus now = gloom_status();
        assert(now.health >= 0 && now.health <= 100 && now.ammo >= 0 && now.kills <= now.enemies);
        if (now.dead || now.won) gloom_reset();
    }
    if (argc > 1) { // picture for a human
        gloom_reset();
        for (int frame = 0; frame < 70; frame++) gloom_frame((GloomInput){.forward = frame < 40, .turn = frame < 20 ? -0.9f : 0, .fire = frame == 68}, 1 / 60.0f, actual);
        FILE *file = fopen(argv[1], "wb");
        fprintf(file, "P6 %d %d 255\n", GLOOM_WIDTH, GLOOM_HEIGHT);
        for (int i = 0; i < GLOOM_WIDTH * GLOOM_HEIGHT; i++) fwrite(&actual[i], 1, 3, file);
        fclose(file);
    }
    puts("ok");
}
