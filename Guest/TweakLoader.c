// LiveContainer loads TweakLoader.dylib into every IPA app. This takes its place, loads the original
// (renamed LCTweakLoader.dylib) and then the back button.
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

__attribute__((constructor)) static void load(void) {
    Dl_info self;
    char real[PATH_MAX], path[PATH_MAX];
    // LiveContainer can reach this file through a link in Documents, so find the real folder.
    if (!dladdr((void *)load, &self) || !realpath(self.dli_fname, real)) return;
    const char *tweaks = getenv("LC_GLOBAL_TWEAKS_FOLDER");
    if (tweaks) setenv("XL_TWEAKS_FOLDER", tweaks, 1); // LiveContainer's loader clears its own; for Tweaks.m
    const char *folder = dirname(real), *names[] = {"LCTweakLoader.dylib", "XLGuest.dylib"};
    for (int i = 0; i < 2; i++) {
        snprintf(path, sizeof path, "%s/%s", folder, names[i]);
        if (!dlopen(path, RTLD_LAZY | RTLD_GLOBAL)) fprintf(stderr, "XLauncher: %s\n", dlerror());
    }
}
