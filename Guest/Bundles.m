// In the switcher's helper process iOS only runs code from XLauncher's folder after LiveContainer's dlopen moves it.
// LiveContainer does that for what an app links or dlopens, but not for NSBundle, which Unity games use for UnityFramework.
#import "Guest.h"
#import <dlfcn.h>
@import ObjectiveC;

@interface NSUserDefaults (LiveContainer)
+ (bool)isLiveProcess;
@end

static void *(*helperDlopen)(const char *path, int mode);

static void preload(NSBundle *bundle) {
    if (!bundle.isLoaded && bundle.executablePath) helperDlopen(bundle.executablePath.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
}

__attribute__((constructor)) static void XLFixBundleLoading(void) {
    helperDlopen = dlsym(RTLD_DEFAULT, "jitless_hook_dlopen");
    if (!XLGuestID() || !NSUserDefaults.isLiveProcess || !helperDlopen) return;
    Method load = class_getInstanceMethod(NSBundle.class, @selector(load));
    Method loadWithError = class_getInstanceMethod(NSBundle.class, @selector(loadAndReturnError:));
    BOOL (*originalLoad)(id, SEL) = (void *)method_getImplementation(load);
    BOOL (*originalLoadWithError)(id, SEL, NSError **) = (void *)method_getImplementation(loadWithError);
    method_setImplementation(load, imp_implementationWithBlock(^BOOL(NSBundle *bundle) {
        preload(bundle);
        return originalLoad(bundle, @selector(load));
    }));
    method_setImplementation(loadWithError, imp_implementationWithBlock(^BOOL(NSBundle *bundle, NSError **error) {
        preload(bundle);
        return originalLoadWithError(bundle, @selector(loadAndReturnError:), error);
    }));
}
