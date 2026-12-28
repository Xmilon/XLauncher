// iOS stops an app that it pauses while the app holds a lock on a file (0xDEAD10CC), unless the file carries a mark that says
// it may. In the switcher's helper process that hits every app with a database that stays open: Spotify died each time its music
// stopped in the background, such as for a video in another app, and so never played on afterwards.
// LiveContainer marks files too (Dead10ccFix.m), but only once the app has no background task left, and Spotify always has one.
#import "Guest.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <sys/xattr.h>
#import <unistd.h>

@interface NSUserDefaults (LiveContainer)
+ (bool)isLiveProcess;
@end

/// Every file open for writing, locked or not: a lock can come right before the pause. Only this app uses its files.
static void markOpenFiles(void) {
    const char *name = "com.apple.runningboard.can-suspend-locked";
    for (int file = 0, end = getdtablesize(); file < end; file++) {
        int flags = fcntl(file, F_GETFL);
        struct stat info;
        char mark = 0;
        if (flags < 0 || (flags & O_ACCMODE) == O_RDONLY || fstat(file, &info) || !S_ISREG(info.st_mode)) continue;
        if (fgetxattr(file, name, &mark, 1, 0, 0) == 1 && mark) continue;
        mark = 1;
        fsetxattr(file, name, &mark, 1, 0, 0);
    }
}

__attribute__((constructor)) static void XLAllowPause(void) {
    if (!XLGuestID() || !NSUserDefaults.isLiveProcess) return;
    dispatch_queue_t queue = dispatch_queue_create("com.xlauncher.pause", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0));
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_event_handler(timer, ^{ markOpenFiles(); });
    dispatch_source_set_timer(timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    dispatch_resume(timer);
    // Again while it works in the background, for files it opens there. In front nothing runs.
    void (^every)(uint64_t) = ^(uint64_t seconds) {
        dispatch_source_set_timer(timer, seconds ? DISPATCH_TIME_NOW : DISPATCH_TIME_FOREVER, seconds ? seconds * NSEC_PER_SEC : DISPATCH_TIME_FOREVER, NSEC_PER_SEC / 2);
    };
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:@"UIApplicationDidEnterBackgroundNotification" object:nil queue:nil usingBlock:^(NSNotification *note) { every(3); }];
    [center addObserverForName:@"UIApplicationWillEnterForegroundNotification" object:nil queue:nil usingBlock:^(NSNotification *note) { every(0); }];
}
