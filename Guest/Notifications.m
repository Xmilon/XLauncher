// Lets apps inside XLauncher post local notifications. iOS only knows XLauncher, so they are posted as XLauncher's,
// named after the app and tagged with it. XLauncher opens that app when one is tapped (Sources/AppDelegate.swift).
// Remote push cannot work: it needs the app's own entitlement from Apple.
#import "Guest.h"
@import ObjectiveC;
@import UserNotifications;

@interface UNUserNotificationCenter (Private)
@property(nonatomic, copy) NSString *bundleIdentifier;
@end

@interface NSUserDefaults (LiveContainer)
+ (NSBundle *)lcMainBundle;
@end

static NSString *const tagKey = @"XLauncherApp";

static id of(id value, Class cls) { return [value isKindOfClass:cls] ? value : nil; }

/// A copy of the app's largest icon file, since iOS moves an attachment's file away.
static UNNotificationAttachment *icon(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSDictionary *icons = of(of(info[@"CFBundleIcons"], NSDictionary.class)[@"CFBundlePrimaryIcon"], NSDictionary.class);
    NSArray *prefixes = of(icons[@"CFBundleIconFiles"], NSArray.class) ?: of(info[@"CFBundleIconFiles"], NSArray.class)
        ?: (of(info[@"CFBundleIconFile"], NSString.class) ? @[info[@"CFBundleIconFile"]] : @[]);
    NSString *folder = NSBundle.mainBundle.bundlePath, *best = nil;
    unsigned long long largest = 0;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        if (![name.pathExtension isEqual:@"png"]) continue;
        for (id prefix in prefixes) {
            if (![prefix isKindOfClass:NSString.class] || ![name hasPrefix:prefix]) continue;
            unsigned long long size = [NSFileManager.defaultManager attributesOfItemAtPath:[folder stringByAppendingPathComponent:name] error:nil].fileSize;
            if (size > largest) { largest = size; best = name; }
        }
    }
    if (!best) return nil;
    NSString *copy = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"png"]];
    if (![NSFileManager.defaultManager copyItemAtPath:[folder stringByAppendingPathComponent:best] toPath:copy error:nil]) return nil;
    return [UNNotificationAttachment attachmentWithIdentifier:@"icon" URL:[NSURL fileURLWithPath:copy] options:nil error:nil];
}

/// All apps here post as XLauncher, so "remove all" removes only this app's.
static void hookRemoveAll(SEL removeAll, SEL list, SEL remove) {
    XLReplace(UNUserNotificationCenter.class, removeAll, ^(UNUserNotificationCenter *self) {
        ((void (*)(id, SEL, void (^)(NSArray *)))objc_msgSend)(self, list, ^(NSArray *items) {
            NSMutableArray *ids = [NSMutableArray new];
            for (id item in items) {
                UNNotificationRequest *request = [item isKindOfClass:UNNotification.class] ? [item request] : item;
                if ([request.content.userInfo[tagKey] isEqual:XLGuestID()]) [ids addObject:request.identifier];
            }
            ((void (*)(id, SEL, NSArray *))objc_msgSend)(self, remove, ids);
        });
    });
}

__attribute__((constructor)) static void XLHookNotifications(void) {
    if (!XLGuestID() || ![NSUserDefaults respondsToSelector:@selector(lcMainBundle)]) return;
    // In the switcher's helper process LiveContainer's bundle is the helper inside XLauncher.app.
    NSString *app = NSUserDefaults.lcMainBundle.bundlePath;
    while (app.length > 1 && ![app.pathExtension isEqual:@"app"]) app = app.stringByDeletingLastPathComponent;
    NSString *xlauncher = [NSBundle bundleWithPath:app].bundleIdentifier;
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    if (!xlauncher || ![center respondsToSelector:@selector(setBundleIdentifier:)]) return;
    center.bundleIdentifier = xlauncher; // else iOS drops them: it does not know the app's own bundle ID

    SEL add = @selector(addNotificationRequest:withCompletionHandler:);
    __block void (*original)(id, SEL, UNNotificationRequest *, void (^)(NSError *)) = NULL;
    original = (void *)XLReplace(UNUserNotificationCenter.class, add, ^(id self, UNNotificationRequest *request, void (^handler)(NSError *)) {
        UNMutableNotificationContent *content = [request.content mutableCopy];
        NSMutableDictionary *info = [content.userInfo mutableCopy] ?: [NSMutableDictionary new];
        info[tagKey] = XLGuestID();
        content.userInfo = info;
        content.title = content.title.length ? [NSString stringWithFormat:@"%@: %@", XLGuestName(), content.title] : XLGuestName();
        UNNotificationAttachment *picture = content.attachments.count ? nil : icon();
        if (picture) content.attachments = @[picture];
        original(self, add, [UNNotificationRequest requestWithIdentifier:request.identifier content:content trigger:request.trigger], handler);
    });
    hookRemoveAll(@selector(removeAllPendingNotificationRequests), @selector(getPendingNotificationRequestsWithCompletionHandler:),
                  @selector(removePendingNotificationRequestsWithIdentifiers:));
    hookRemoveAll(@selector(removeAllDeliveredNotifications), @selector(getDeliveredNotificationsWithCompletionHandler:),
                  @selector(removeDeliveredNotificationsWithIdentifiers:));
}
