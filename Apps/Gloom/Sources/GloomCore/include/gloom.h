// A small first-person shooter. Walls are drawn by machine code that is generated when the game starts,
// the way Wolfenstein 3D's "compiled scalers" worked, so it needs JIT.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { GLOOM_WIDTH = 640, GLOOM_HEIGHT = 296 };

typedef struct { float forward, strafe, turn; bool fire; } GloomInput;
typedef struct { int health, ammo, kills, enemies; bool won, dead; } GloomStatus;

/// Generates the drawing code. Returns NULL, or why the game cannot run.
const char *gloom_start(void);
void gloom_reset(void);
/// Advances the game by some seconds and draws a frame of RGBA pixels.
void gloom_frame(GloomInput input, float seconds, uint32_t *pixels);
GloomStatus gloom_status(void);

// For check/
/// Writes the arm64 code that draws one wall column of a given height. Returns the number of instructions.
size_t gloom_generate(uint32_t *code, int height);
int gloom_first_row(int height);
