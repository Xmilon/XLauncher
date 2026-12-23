// Gives the IPA app JIT before its code starts, if it is turned on for this app in XLauncher.
#import "Guest.h"
@import UserNotifications;
#import "../Debugger/XLHelper.h"

@interface NSUserDefaults (LiveContainer)
+ (NSDictionary *)guestAppInfo;
+ (NSBundle *)lcMainBundle;
+ (bool)isLiveProcess;
@end

/// In the switcher XLauncher starts the debugger (Sources/JIT.swift), because a helper process cannot start another one.
/// It leaves this file in the app's data folder first; the app's code must not run before the debugger is there.
static void waitForXLauncher(void) {
    NSString *marker = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/XLauncher-jit"];
    if (![NSFileManager.defaultManager removeItemAtPath:marker error:nil]) return;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    for (int i = 0; i < 120 && !XLIsDebugged(); i++) usleep(100000);
    XLNoteJITSetup(CFAbsoluteTimeGetCurrent() - start);
    XLShowToast(XLIsDebugged() ? @"JIT on" : @"JIT off: the debugger did not answer");
}

__attribute__((constructor)) static void XLEnableJIT(void) {
    if (!XLGuestID() || ![NSUserDefaults.guestAppInfo[@"isJITNeeded"] boolValue]) return;
    if (NSUserDefaults.isLiveProcess) { waitForXLauncher(); return; }
    NSString *skip = [XLSharedFolder() stringByAppendingPathComponent:@"skip-jit"];
    if ([NSFileManager.defaultManager removeItemAtPath:skip error:nil]) return; // the user chose to open it without JIT

    NSData *pairing = [NSData dataWithContentsOfFile:[XLSharedFolder() stringByAppendingPathComponent:@"pairing.plist"]];
    NSString *script = NSUserDefaults.guestAppInfo[@"jitLaunchScriptJs"];
    if (!script.length) {
        NSData *universal = [NSData dataWithContentsOfFile:[NSUserDefaults.lcMainBundle.bundlePath stringByAppendingPathComponent:@"universal.js"]];
        script = [universal base64EncodedStringWithOptions:0];
    }
    if (!pairing || !script) { XLShowToast(@"JIT off: set it up in XLauncher"); return; }

    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    __block NSString *failure;
    dispatch_semaphore_t failed = dispatch_semaphore_create(0);
    NSString *logPath = [XLSharedFolder() stringByAppendingPathComponent:@"jit.log"];
    [NSFileManager.defaultManager createFileAtPath:logPath contents:nil attributes:nil];
    NSFileHandle *log = [NSFileHandle fileHandleForWritingAtPath:logPath];
    // The helper stays attached until the app says its JIT memory is ready, so do not wait for it to finish.
    XLRunHelper(@{@"mode": @"jit", @"pid": @(getpid()), @"pairing": pairing, @"script": script}, ^(NSString *text) {
        [log writeData:[[text stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    }, ^(NSString *error) {
        failure = error;
        if (error) [log writeData:[[@"error: " stringByAppendingString:error] dataUsingEncoding:NSUTF8StringEncoding]];
        dispatch_semaphore_signal(failed);
    });
    // iOS kills apps that take about 20 seconds to start.
    for (int i = 0; i < 120 && !XLIsDebugged(); i++)
        if (dispatch_semaphore_wait(failed, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10)) == 0) break;
    XLNoteJITSetup(CFAbsoluteTimeGetCurrent() - start);
    XLShowToast(XLIsDebugged() ? @"JIT on" : [@"JIT off: " stringByAppendingString:failure ?: @"the debugger did not answer"]);

    // XLauncher turned Mobile Data off for the debugger (Sources/JIT.swift): turn it on again, whether JIT worked or not.
    NSString *marker = [XLSharedFolder() stringByAppendingPathComponent:@"mobile-data-off"];
    NSString *link = [NSString stringWithContentsOfFile:marker encoding:NSUTF8StringEncoding error:nil];
    if (!link || ![NSFileManager.defaultManager removeItemAtPath:marker error:nil]) return;
    __block id observer = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [NSNotificationCenter.defaultCenter removeObserver:observer];
        if ([link isEqual:@"quiet"]) { // an automation does it (Sources/JIT.swift)
            UNMutableNotificationContent *content = [UNMutableNotificationContent new];
            content.title = @"Mobile Data on";
            content.interruptionLevel = UNNotificationInterruptionLevelPassive;
            [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:[UNNotificationRequest requestWithIdentifier:[@"XLauncherMobileData" stringByAppendingString:NSUUID.UUID.UUIDString] content:content trigger:nil] withCompletionHandler:nil];
            return;
        }
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:link] options:@{} completionHandler:nil];
    }];
}
