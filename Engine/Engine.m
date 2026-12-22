#import "Engine.h"
#import <dlfcn.h>
#import <stdbool.h>

// Declared here and looked up at run time: the classes live in libraries this one does not link to.
@interface LCAppInfo : NSObject
@property bool spoofSDKVersion;
- (instancetype)initWithBundlePath:(NSString *)bundlePath;
- (void)patchExecAndSignIfNeedWithCompletionHandler:(void (^)(bool success, NSString *errorInfo))finished progressHandler:(void (^)(NSProgress *progress))progress forceSign:(BOOL)forceSign;
@end

@interface LCUtils : NSObject
+ (NSString *)getCertTeamIdWithKeyData:(NSData *)keyData password:(NSString *)password;
@end

@interface LCSharedUtils : NSObject
+ (NSString *)teamIdentifier;
+ (NSString *)appGroupID;
+ (NSString *)certificatePassword;
@end

static void *interface(void) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ handle = dlopen("@executable_path/Frameworks/LCInterface.framework/LiveContainerSwiftUI", RTLD_LAZY); });
    return handle;
}

int XLExtract(NSString *file, NSString *folder, NSProgress *progress) {
    int (*extract)(NSString *, NSString *, NSProgress *) = interface() ? dlsym(interface(), "extract") : NULL;
    return extract ? extract(file, folder, progress) : -1;
}

void XLSignApp(NSString *bundlePath, BOOL isNew, void (^finished)(NSString *)) {
    LCAppInfo *app = interface() ? [[NSClassFromString(@"LCAppInfo") alloc] initWithBundlePath:bundlePath] : nil;
    if (!app) { finished(@"LiveContainer's code is missing."); return; }
    if (isNew) app.spoofSDKVersion = true; // LiveContainer's default: apps built for older iOS behave as they expect
    [app patchExecAndSignIfNeedWithCompletionHandler:^(bool success, NSString *error) {
        (void)app; // keep it alive until signing ends
        finished(success ? nil : error ?: @"Unknown signing error");
    } progressHandler:^(NSProgress *progress) {} forceSign:NO];
}

BOOL XLHasCertificate(void) { return [NSClassFromString(@"LCSharedUtils") certificatePassword] != nil; }

NSString *XLImportCertificate(NSData *p12, NSString *password) {
    Class shared = NSClassFromString(@"LCSharedUtils");
    NSString *team = interface() ? [NSClassFromString(@"LCUtils") getCertTeamIdWithKeyData:p12 password:password] : nil;
    if (!team) return @"Wrong password, or not a certificate file.";
    if (![team isEqualToString:[shared teamIdentifier]]) return @"This certificate belongs to a different Apple account than XLauncher.";
    // The same places LiveContainer's own settings screen writes to.
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:[shared appGroupID]];
    [defaults setObject:p12 forKey:@"LCCertificateData"];
    [defaults setObject:password forKey:@"LCCertificatePassword"];
    [defaults setObject:NSDate.date forKey:@"LCCertificateUpdateDate"];
    [NSUserDefaults.standardUserDefaults setObject:[shared appGroupID] forKey:@"LCAppGroupID"];
    return nil;
}
