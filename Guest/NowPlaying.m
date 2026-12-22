// In the switcher's helper process iOS credits music to the helper, which it cannot open, so a tap on the player in the
// Dynamic Island or on the Lock Screen did nothing. Name XLauncher as the app behind it, like WebKit does for Safari.
#import "Guest.h"
#import <dlfcn.h>
@import ObjectiveC;

@interface NSUserDefaults (LiveContainer)
+ (bool)isLiveProcess;
+ (NSBundle *)lcMainBundle;
@end

@interface MPNowPlayingInfoCenter : NSObject
- (void)setNowPlayingInfo:(NSDictionary *)info;
@end

static void nameParent(void) {
    static CFTypeRef (*localOrigin)(void);
    static void (*setParent)(CFTypeRef origin, CFStringRef bundleID);
    static NSString *parent;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *remote = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        localOrigin = remote ? dlsym(remote, "MRMediaRemoteGetLocalOrigin") : NULL;
        setParent = remote ? dlsym(remote, "MRMediaRemoteSetParentApplication") : NULL;
        NSString *helper = NSUserDefaults.lcMainBundle.bundleIdentifier;
        if ([helper hasSuffix:@".LiveProcess"]) parent = [helper stringByDeletingPathExtension];
        NSLog(@"[XLauncher] music parent: %@", localOrigin && setParent && parent ? @"set" : @"not available");
    });
    if (localOrigin && setParent && parent) setParent(localOrigin(), (__bridge CFStringRef)parent);
}

__attribute__((constructor)) static void XLFixNowPlaying(void) {
    if (!XLGuestID() || !NSUserDefaults.isLiveProcess) return;
    // MediaPlayer loads only in apps that use it, maybe after this, so wait until the app is up.
    [NSNotificationCenter.defaultCenter addObserverForName:@"UIApplicationDidFinishLaunchingNotification" object:nil queue:nil usingBlock:^(NSNotification *note) {
        Method method = class_getInstanceMethod(NSClassFromString(@"MPNowPlayingInfoCenter"), @selector(setNowPlayingInfo:));
        if (!method) return;
        void (*original)(id, SEL, NSDictionary *) = (void *)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^(id center, NSDictionary *info) {
            nameParent();
            original(center, @selector(setNowPlayingInfo:), info);
        }));
    }];
}
