#pragma once
#include "gloom.h"

// Wall heights are rounded to even numbers: half the code, and nobody sees the difference.
enum { GLOOM_SCALER_STEP = 2, GLOOM_SCALERS = 600 };
typedef void (*GloomScaler)(uint32_t *pixel, const uint32_t *texels);

#if defined(__APPLE__) && defined(__aarch64__)
GloomScaler gloom_scaler(int index);
#else
GloomScaler gloom_portable(int index);
#define gloom_scaler gloom_portable
#endif
