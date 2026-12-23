// Notes which tweaks loaded, for the logs of iosxinject (tools/control/src/device.rs reads and deletes the file).
// LiveContainer has loaded them just before this runs: no file at all means that one ended the app on the way.
#import "Guest.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <execinfo.h>
#import <fcntl.h>
#import <signal.h>
#import <unistd.h>

@interface NSUserDefaults (LiveContainer)
+ (NSDictionary *)guestAppInfo;
@end

static BOOL isLoaded(NSString *file) {
    NSString *ending = [@"/" stringByAppendingString:file.lastPathComponent]; // LiveContainer may load it from another folder
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && [@(name) hasSuffix:ending]) return YES;
    }
    return NO;
}

static void save(NSArray *tweaks, BOOL running) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"app": XLGuestID(), @"tweaks": tweaks, @"running": @(running)} options:0 error:nil];
    // In the app's data folder: the switcher's helper process cannot write to XLauncher's.
    [data writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/XLauncher-tweaks.json"] atomically:YES];
}

static char crashFile[1024];

/// Where it crashed, for XLauncher's logs (Sources/Crashes.swift takes the file). Then the crash goes on as before.
static void noteCrash(int number, siginfo_t *info, void *context) {
    signal(number, SIG_DFL);
    int file = open(crashFile, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (file >= 0) {
        const char *name = number < NSIG ? sys_signame[number] : "?"; // such as "segv"
        write(file, "Signal ", 7);
        write(file, name, strlen(name));
        write(file, "\n", 1);
        void *calls[64];
        backtrace_symbols_fd(calls, backtrace(calls, 64), file);
        close(file);
    }
    raise(number);
}

/// Only in apps with tweaks: games with their own engine use these signals themselves.
static void watchForCrashes(void) {
    strlcpy(crashFile, [NSHomeDirectory() stringByAppendingPathComponent:@"Library/XLauncher-crash.txt"].fileSystemRepresentation, sizeof(crashFile));
    for (NSNumber *number in @[@SIGSEGV, @SIGBUS, @SIGILL, @SIGTRAP, @SIGABRT, @SIGFPE]) {
        struct sigaction old, action = {.sa_sigaction = noteCrash, .sa_flags = SA_SIGINFO};
        sigaction(number.intValue, NULL, &old);
        if (old.sa_handler == SIG_DFL) sigaction(number.intValue, &action, NULL);
    }
}

__attribute__((constructor)) static void XLNoteTweaks(void) {
    NSString *folder = XLGuestID() ? NSUserDefaults.guestAppInfo[@"LCTweakFolder"] : nil;
    const char *all = getenv("XL_TWEAKS_FOLDER");
    if (!folder.length || !all) return;
    void *(*open)(const char *, int) = dlsym(RTLD_DEFAULT, "jitless_hook_dlopen") ?: (void *)dlopen; // see Bundles.m
    NSString *root = [@(all) stringByAppendingPathComponent:folder];
    NSMutableArray *tweaks = [NSMutableArray new];
    NSDirectoryEnumerator *files = [NSFileManager.defaultManager enumeratorAtPath:root];
    for (NSString *file in files) {
        if ([file hasSuffix:@".disabled"]) { [files skipDescendants]; continue; }
        if (![file hasSuffix:@".dylib"]) continue;
        NSMutableDictionary *tweak = [@{@"file": file} mutableCopy];
        if (!isLoaded(file)) {
            dlerror();
            // Again, only to hear why: the first error went to an alert.
            if (!open([root stringByAppendingPathComponent:file].fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL)) tweak[@"error"] = @(dlerror() ?: "no reason given");
        }
        [tweaks addObject:tweak];
    }
    if (tweaks.count) watchForCrashes();
    save(tweaks, NO);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ save(tweaks, YES); });
}
