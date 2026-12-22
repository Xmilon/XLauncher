#include "jit.h"
#include <string.h>

enum { TEXTURE = 64 };

int gloom_first_row(int height) { return height >= GLOOM_HEIGHT ? 0 : (GLOOM_HEIGHT - height) / 2; }

// Arguments: x0 = first pixel to draw, x1 = the 64 texels of this column.
size_t gloom_generate(uint32_t *code, int height) {
    size_t count = 0;
    int top = (GLOOM_HEIGHT - height) / 2, loaded = -1;
    for (int y = gloom_first_row(height); y < GLOOM_HEIGHT && y < top + height; y++) {
        int texel = (y - top) * TEXTURE / height;
        if (texel != loaded) code[count++] = 0xB9400022 | (uint32_t)texel << 10; // ldr w2, [x1, #texel * 4]
        loaded = texel;
        code[count++] = 0xB9000002;                                              // str w2, [x0]
        code[count++] = 0x91000000 | (uint32_t)(GLOOM_WIDTH * 4) << 10;          // add x0, x0, #bytes per row
    }
    code[count++] = 0xD65F03C0; // ret
    return count;
}

#if defined(__APPLE__) && defined(__aarch64__)
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/ucontext.h>
#include <unistd.h>

extern int csops(pid_t pid, unsigned int ops, void *address, size_t size);

static GloomScaler scalers[GLOOM_SCALERS + 1];
GloomScaler gloom_scaler(int index) { return scalers[index]; }

// iOS 26 and later only run memory that a debugger prepared. These breakpoints ask XLauncher's debugger
// (StikJIT's "universal" script) to do that.
__attribute__((naked, noinline)) static void *prepare_region(void *address, size_t length) {
    __asm__("mov x16, #1\n brk #0xf00d\n ret");
}
__attribute__((naked, noinline)) static void detach_debugger(void) {
    __asm__("mov x16, #0\n brk #0xf00d\n ret");
}
// Older chips need no script, so nobody answers: step over the breakpoint instead of crashing.
static void skip_breakpoint(int signal, siginfo_t *info, void *context) {
    ((ucontext_t *)context)->uc_mcontext->__ss.__pc += 4;
}

const char *gloom_start(void) {
    if (scalers[1]) return NULL;
    uint32_t flags = 0;
    if (csops(getpid(), 0, &flags, sizeof flags) || !(flags & 0x10000000)) // CS_DEBUGGED
        return "JIT is off. In XLauncher, touch and hold Gloom, tap Settings and turn on Open with JIT.";

    size_t size = 4 << 20;
    void *run = mmap(NULL, size, PROT_READ | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (run == MAP_FAILED) return "iOS did not allow memory for generated code.";
    struct sigaction skip = {.sa_sigaction = skip_breakpoint, .sa_flags = SA_SIGINFO}, previous;
    sigaction(SIGTRAP, &skip, &previous);
    prepare_region(run, size);

    // The same memory at a second address, writable there and executable at the first.
    vm_address_t writable = 0;
    vm_prot_t current, maximum;
    kern_return_t result = vm_remap(mach_task_self(), &writable, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(), (vm_address_t)run, false, &current, &maximum, VM_INHERIT_NONE);
    if (result == KERN_SUCCESS) result = vm_protect(mach_task_self(), writable, size, false, VM_PROT_READ | VM_PROT_WRITE);
    if (result != KERN_SUCCESS) {
        detach_debugger();
        sigaction(SIGTRAP, &previous, NULL);
        return "iOS did not allow writing generated code.";
    }
    uint32_t *write = (uint32_t *)writable, *code = run;
    size_t used = 0;
    for (int i = 1; i <= GLOOM_SCALERS; i++) {
        scalers[i] = (GloomScaler)(void *)(code + used);
        used += gloom_generate(write + used, i * GLOOM_SCALER_STEP);
    }
    sys_icache_invalidate(run, used * 4);
    vm_deallocate(mach_task_self(), writable, size);
    detach_debugger();
    sigaction(SIGTRAP, &previous, NULL);
    return NULL;
}
#else
// For check/ on a PC: the same scaler in C, so the game can be tested without arm64.
static int drawing;
static void portable(uint32_t *pixel, const uint32_t *texels) {
    int height = drawing * GLOOM_SCALER_STEP, top = (GLOOM_HEIGHT - height) / 2;
    for (int y = gloom_first_row(height); y < GLOOM_HEIGHT && y < top + height; y++, pixel += GLOOM_WIDTH) *pixel = texels[(y - top) * TEXTURE / height];
}
const char *gloom_start(void) { return NULL; }
GloomScaler gloom_portable(int index) { drawing = index; return portable; }
#endif
