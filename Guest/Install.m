// tools/renew writes Library/XLauncher/installing before it installs XLauncher again. iOS refuses to replace an app
// while one of its helper processes runs, such as an app playing music, so the helper quits. XLauncher closes its apps
// properly first if it runs itself (Sources/InstallSignal.swift); this is for when it is suspended.
#import "Guest.h"
#import <fcntl.h>

@interface NSUserDefaults (XLInstall)
+ (bool)isLiveProcess;
@end

__attribute__((constructor)) static void XLQuitForInstall(void) {
    if (!XLGuestID() || !NSUserDefaults.isLiveProcess) return;
    NSString *file = [XLSharedFolder() stringByAppendingPathComponent:@"installing"];
    int folder = open(XLSharedFolder().fileSystemRepresentation, O_EVTONLY);
    if (folder < 0) return;
    dispatch_source_t watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, folder, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
    dispatch_source_set_event_handler(watch, ^{
        if (![NSFileManager.defaultManager fileExistsAtPath:file]) return;
        // XLauncher, if it runs, closes this app properly sooner.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(0); });
    });
    dispatch_resume(watch);
    static dispatch_source_t keep; keep = watch;
}
