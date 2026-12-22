// Asks before an IPA app may use something private, per app. iOS itself only knows XLauncher.
// shortcut: hooks the public request calls, which stops normal apps but not a hostile one; real isolation needs a separate install.
#import "Guest.h"
@import ObjectiveC;
@import AVFoundation;
@import Contacts;
@import CoreLocation;
@import EventKit;
@import Photos;
@import UserNotifications;

@interface NSUserDefaults (LiveContainer)
+ (bool)isLiveProcess;
@end

static NSString *file(void) {
    // The switcher's helper process may only write to the app's own folder, so answers are separate there.
    if (NSUserDefaults.isLiveProcess) return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/XLauncher-permissions.plist"];
    return [XLSharedFolder() stringByAppendingFormat:@"/Permissions/%@.plist", XLGuestID()];
}

/// @YES, @NO, or nil when not asked yet.
static NSNumber *answer(NSString *permission) {
    return [NSDictionary dictionaryWithContentsOfFile:file()][permission];
}

static void save(NSString *permission, BOOL allowed) {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:file()] ?: [NSMutableDictionary new];
    all[permission] = @(allowed);
    [NSFileManager.defaultManager createDirectoryAtPath:file().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [all writeToFile:file() atomically:YES];
}

static void ask(NSString *permission, NSString *description, void (^then)(BOOL allowed)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSMutableDictionary<NSString *, NSMutableArray *> *waiting; // main thread only: one question at a time per permission
        NSNumber *known = answer(permission);
        if (known) { then(known.boolValue); return; }
        if (!waiting) waiting = [NSMutableDictionary new];
        if (waiting[permission]) { [waiting[permission] addObject:then]; return; }
        waiting[permission] = [NSMutableArray arrayWithObject:then];
        void (^finish)(BOOL) = ^(BOOL allowed) {
            save(permission, allowed);
            NSArray *callbacks = waiting[permission];
            [waiting removeObjectForKey:permission];
            for (void (^callback)(BOOL) in callbacks) callback(allowed);
        };
        XLAsk(@"hand.raised.fill", [NSString stringWithFormat:@"Allow “%@” to use %@?", XLGuestName(), description],
              @"You can change this in XLauncher, in the app's settings.", @"Don't Allow", @"Allow", finish);
    });
}

IMP XLReplace(Class cls, SEL selector, id block) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NULL;
    IMP original = method_getImplementation(method), hook = imp_implementationWithBlock(block);
    // Adding first keeps a superclass's method intact when cls only inherits it.
    if (!class_addMethod(cls, selector, hook, method_getTypeEncoding(method))) method_setImplementation(method, hook);
    return original;
}
static IMP replaceClassMethod(Class cls, SEL selector, id block) { return XLReplace(object_getClass(cls), selector, block); }

/// Status enums where 0 is "not determined" and 2 is "denied".
static void hookStatus(Class cls, SEL selector, NSString *permission) {
    __block NSInteger (*original)(id, SEL) = NULL;
    original = (void *)replaceClassMethod(cls, selector, ^NSInteger(id self) {
        NSNumber *known = answer(permission);
        return !known ? 0 : known.boolValue ? original(self, selector) : 2;
    });
}
static void hookStatusFor(Class cls, SEL selector, NSString *(^permissionFor)(NSInteger kind)) {
    __block NSInteger (*original)(id, SEL, NSInteger) = NULL;
    original = (void *)replaceClassMethod(cls, selector, ^NSInteger(id self, NSInteger kind) {
        NSNumber *known = answer(permissionFor(kind));
        return !known ? 0 : known.boolValue ? original(self, selector, kind) : 2;
    });
}

static void hookCapture(void) {
    Class cls = AVCaptureDevice.class;
    SEL request = @selector(requestAccessForMediaType:completionHandler:), status = @selector(authorizationStatusForMediaType:);
    NSString *(^permissionFor)(NSString *) = ^NSString *(NSString *type) {
        return [type isEqual:AVMediaTypeVideo] ? @"camera" : [type isEqual:AVMediaTypeAudio] ? @"microphone" : nil;
    };
    __block void (*originalRequest)(id, SEL, NSString *, void (^)(BOOL)) = NULL;
    originalRequest = (void *)replaceClassMethod(cls, request, ^(id self, NSString *type, void (^handler)(BOOL)) {
        NSString *permission = permissionFor(type);
        if (!permission) { originalRequest(self, request, type, handler); return; }
        ask(permission, [@"the " stringByAppendingString:permission], ^(BOOL allowed) {
            if (allowed) originalRequest(self, request, type, handler); else if (handler) handler(NO);
        });
    });
    __block NSInteger (*originalStatus)(id, SEL, NSString *) = NULL;
    originalStatus = (void *)replaceClassMethod(cls, status, ^NSInteger(id self, NSString *type) {
        NSString *permission = permissionFor(type);
        NSNumber *known = permission ? answer(permission) : @YES;
        return !known ? 0 : known.boolValue ? originalStatus(self, status, type) : 2;
    });
}

static void hookMicrophone(void) {
    // Both use FourCC answers: 'undt', 'deny', 'grnt'.
    for (Class cls in @[AVAudioSession.class, AVAudioApplication.class]) {
        SEL status = @selector(recordPermission);
        __block NSInteger (*originalStatus)(id, SEL) = NULL;
        originalStatus = (void *)XLReplace(cls, status, ^NSInteger(id self) {
            NSNumber *known = answer(@"microphone");
            return !known ? 'undt' : known.boolValue ? originalStatus(self, status) : 'deny';
        });
    }
    void (^hook)(Class, SEL) = ^(Class cls, SEL request) {
        __block void (*original)(id, SEL, void (^)(BOOL)) = NULL;
        original = (void *)XLReplace(cls, request, ^(id self, void (^handler)(BOOL)) {
            ask(@"microphone", @"the microphone", ^(BOOL allowed) {
                if (allowed) original(self, request, handler); else if (handler) handler(NO);
            });
        });
    };
    hook(AVAudioSession.class, @selector(requestRecordPermission:));
    hook(object_getClass(AVAudioApplication.class), @selector(requestRecordPermissionWithCompletionHandler:));
}

static void hookLocation(void) {
    Class cls = CLLocationManager.class;
    SEL status = @selector(authorizationStatus);
    __block int (*originalStatus)(id, SEL) = NULL;
    originalStatus = (void *)XLReplace(cls, status, ^int(id self) {
        NSNumber *known = answer(@"location");
        return !known ? 0 : known.boolValue ? originalStatus(self, status) : 2;
    });
    for (NSString *name in @[@"requestWhenInUseAuthorization", @"requestAlwaysAuthorization"]) {
        SEL request = NSSelectorFromString(name);
        __block void (*original)(id, SEL) = NULL;
        original = (void *)XLReplace(cls, request, ^(CLLocationManager *self) {
            ask(@"location", @"your location", ^(BOOL allowed) {
                if (allowed) original(self, request);
                // iOS reports nothing when it already allowed XLauncher, or when we said no.
                if ([self.delegate respondsToSelector:@selector(locationManagerDidChangeAuthorization:)]) [self.delegate locationManagerDidChangeAuthorization:self];
            });
        });
    }
    for (NSString *name in @[@"startUpdatingLocation", @"requestLocation", @"startMonitoringSignificantLocationChanges"]) {
        SEL start = NSSelectorFromString(name);
        __block void (*original)(id, SEL) = NULL;
        original = (void *)XLReplace(cls, start, ^(CLLocationManager *self) {
            if (answer(@"location").boolValue) { original(self, start); return; }
            if ([self.delegate respondsToSelector:@selector(locationManager:didFailWithError:)])
                [self.delegate locationManager:self didFailWithError:[NSError errorWithDomain:kCLErrorDomain code:kCLErrorDenied userInfo:nil]];
        });
    }
}

static void hookPhotos(void) {
    Class cls = PHPhotoLibrary.class;
    hookStatus(cls, @selector(authorizationStatus), @"photos");
    hookStatusFor(cls, @selector(authorizationStatusForAccessLevel:), ^NSString *(NSInteger level) { return @"photos"; });
    SEL request = @selector(requestAuthorization:), requestLevel = @selector(requestAuthorizationForAccessLevel:handler:);
    __block void (*original)(id, SEL, void (^)(NSInteger)) = NULL;
    original = (void *)replaceClassMethod(cls, request, ^(id self, void (^handler)(NSInteger)) {
        ask(@"photos", @"your photos", ^(BOOL allowed) { if (allowed) original(self, request, handler); else handler(2); });
    });
    __block void (*originalLevel)(id, SEL, NSInteger, void (^)(NSInteger)) = NULL;
    originalLevel = (void *)replaceClassMethod(cls, requestLevel, ^(id self, NSInteger level, void (^handler)(NSInteger)) {
        ask(@"photos", @"your photos", ^(BOOL allowed) { if (allowed) originalLevel(self, requestLevel, level, handler); else handler(2); });
    });
}

static void hookRequest(Class cls, SEL request, NSString *permission, NSString *description) {
    __block void (*original)(id, SEL, void (^)(BOOL, NSError *)) = NULL;
    original = (void *)XLReplace(cls, request, ^(id self, void (^handler)(BOOL, NSError *)) {
        ask(permission, description, ^(BOOL allowed) { if (allowed) original(self, request, handler); else if (handler) handler(NO, nil); });
    });
}

static void hookContactsAndCalendars(void) {
    hookStatusFor(CNContactStore.class, @selector(authorizationStatusForEntityType:), ^NSString *(NSInteger type) { return @"contacts"; });
    SEL contacts = @selector(requestAccessForEntityType:completionHandler:);
    __block void (*original)(id, SEL, NSInteger, void (^)(BOOL, NSError *)) = NULL;
    original = (void *)XLReplace(CNContactStore.class, contacts, ^(id self, NSInteger type, void (^handler)(BOOL, NSError *)) {
        ask(@"contacts", @"your contacts", ^(BOOL allowed) { if (allowed) original(self, contacts, type, handler); else handler(NO, nil); });
    });
    hookStatusFor(EKEventStore.class, @selector(authorizationStatusForEntityType:), ^NSString *(NSInteger type) {
        return type == EKEntityTypeEvent ? @"calendar" : @"reminders";
    });
    hookRequest(EKEventStore.class, @selector(requestFullAccessToEventsWithCompletion:), @"calendar", @"your calendar");
    hookRequest(EKEventStore.class, @selector(requestWriteOnlyAccessToEventsWithCompletion:), @"calendar", @"your calendar");
    hookRequest(EKEventStore.class, @selector(requestFullAccessToRemindersWithCompletion:), @"reminders", @"your reminders");
}

static void hookNotifications(void) {
    SEL request = @selector(requestAuthorizationWithOptions:completionHandler:);
    __block void (*original)(id, SEL, NSUInteger, void (^)(BOOL, NSError *)) = NULL;
    original = (void *)XLReplace(UNUserNotificationCenter.class, request, ^(id self, NSUInteger options, void (^handler)(BOOL, NSError *)) {
        ask(@"notifications", @"notifications", ^(BOOL allowed) { if (allowed) original(self, request, options, handler); else if (handler) handler(NO, nil); });
    });
}

__attribute__((constructor)) static void XLHookPermissions(void) {
    if (!XLGuestID()) return;
    hookCapture();
    hookMicrophone();
    hookLocation();
    hookPhotos();
    hookContactsAndCalendars();
    hookNotifications();
}
