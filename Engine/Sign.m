// Signs a whole app the way iOS installs it: every library first, then each extension and the app with their own
// profile's entitlements. LiveContainer signs only apps that run inside it; this is for installing XLauncher itself.
#import "Engine.h"
@import Security;

typedef uint32_t XLCSFlags;
typedef struct CF_BRIDGED_TYPE(id) __SecCode *XLStaticCodeRef;
typedef struct CF_BRIDGED_TYPE(id) __SecCodeSigner *XLCodeSignerRef;
extern const CFStringRef kSecCodeSignerIdentity, kSecCodeSignerEntitlements, kSecCodeSignerIdentifier;
OSStatus SecCodeSignerCreate(CFDictionaryRef parameters, XLCSFlags flags, XLCodeSignerRef *signer);
OSStatus SecCodeSignerAddSignatureWithErrors(XLCodeSignerRef signer, XLStaticCodeRef code, XLCSFlags flags, CFErrorRef *errors);
OSStatus SecStaticCodeCreateWithPathAndAttributes(CFURLRef path, XLCSFlags flags, CFDictionaryRef attributes, XLStaticCodeRef *code);

/// The entitlements Apple put in the bundle's profile, which is a signed plist.
static NSDictionary *XLProfileEntitlements(NSString *bundle) {
    NSData *profile = [NSData dataWithContentsOfFile:[bundle stringByAppendingPathComponent:@"embedded.mobileprovision"]];
    if (!profile) return nil;
    NSRange start = [profile rangeOfData:[@"<?xml" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, profile.length)];
    NSRange end = [profile rangeOfData:[@"</plist>" dataUsingEncoding:NSUTF8StringEncoding] options:NSDataSearchBackwards range:NSMakeRange(0, profile.length)];
    if (start.location == NSNotFound || end.location == NSNotFound || end.location < start.location) return nil;
    NSData *plist = [profile subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
    return [NSPropertyListSerialization propertyListWithData:plist options:0 format:nil error:nil][@"Entitlements"];
}

/// Code signing wants entitlements as a blob: a magic number and the length in front of the XML.
static NSData *XLEntitlementBlob(NSDictionary *entitlements) {
    NSData *xml = [NSPropertyListSerialization dataWithPropertyList:entitlements format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    uint32_t header[2] = {CFSwapInt32HostToBig(0xfade7171), CFSwapInt32HostToBig((uint32_t)xml.length + 8)};
    NSMutableData *blob = [NSMutableData dataWithBytes:header length:sizeof header];
    [blob appendData:xml];
    return blob;
}

static NSString *XLSignOne(NSString *path, SecIdentityRef identity, NSDictionary *entitlements, NSString *identifier) {
    XLStaticCodeRef code = NULL;
    OSStatus status = SecStaticCodeCreateWithPathAndAttributes((__bridge CFURLRef)[NSURL fileURLWithPath:path], 0, NULL, &code);
    if (status != errSecSuccess) return [NSString stringWithFormat:@"%@: not code (%d)", path.lastPathComponent, (int)status];
    NSMutableDictionary *parameters = [@{(__bridge id)kSecCodeSignerIdentity: (__bridge id)identity} mutableCopy];
    if (entitlements) parameters[(__bridge id)kSecCodeSignerEntitlements] = XLEntitlementBlob(entitlements);
    if (identifier) parameters[(__bridge id)kSecCodeSignerIdentifier] = identifier;
    XLCodeSignerRef signer = NULL;
    status = SecCodeSignerCreate((__bridge CFDictionaryRef)parameters, 0, &signer);
    CFErrorRef error = NULL;
    if (status == errSecSuccess) status = SecCodeSignerAddSignatureWithErrors(signer, code, 0, &error);
    if (signer) CFRelease(signer);
    CFRelease(code);
    if (status == errSecSuccess) return nil;
    NSString *reason = error ? ((__bridge_transfer NSError *)error).localizedDescription : @"";
    return [NSString stringWithFormat:@"%@: %d %@", path.lastPathComponent, (int)status, reason];
}

/// The certificate imported into LiveContainer, with its private key. Nil and a reason when there is none.
static SecIdentityRef XLImportedIdentity(NSString **error) {
    Class shared = NSClassFromString(@"LCSharedUtils");
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:[shared valueForKey:@"appGroupID"]];
    NSData *p12 = [defaults objectForKey:@"LCCertificateData"];
    NSString *password = [defaults objectForKey:@"LCCertificatePassword"];
    if (!p12 || !password) { *error = @"Import the certificate first."; return NULL; }
    CFArrayRef items = NULL;
    OSStatus status = SecPKCS12Import((__bridge CFDataRef)p12, (__bridge CFDictionaryRef)@{(__bridge id)kSecImportExportPassphrase: password}, &items);
    NSArray *imported = (__bridge_transfer NSArray *)items;
    SecIdentityRef identity = status == errSecSuccess && imported.count ? (__bridge SecIdentityRef)imported[0][(__bridge id)kSecImportItemIdentity] : NULL;
    if (!identity) { *error = [NSString stringWithFormat:@"The certificate could not be read (%d).", (int)status]; return NULL; }
    return (SecIdentityRef)CFAutorelease(CFRetain(identity));
}

NSString *XLSignLibrary(NSString *path) {
    NSString *problem = nil;
    SecIdentityRef identity = XLImportedIdentity(&problem);
    // Outside an installed app iOS only accepts code that carries the ID the profile is for: XLauncher's.
    return identity ? XLSignOne(path, identity, nil, NSBundle.mainBundle.bundleIdentifier) : problem;
}

NSData *XLCertificateDER(void) {
    NSString *error = nil;
    SecIdentityRef identity = XLImportedIdentity(&error);
    SecCertificateRef certificate = NULL;
    if (!identity || SecIdentityCopyCertificate(identity, &certificate) != errSecSuccess) return nil;
    return (__bridge_transfer NSData *)SecCertificateCopyData((SecCertificateRef)CFAutorelease(certificate));
}

NSString *XLSignForInstall(NSString *app) {
    NSString *problem = nil;
    SecIdentityRef identity = XLImportedIdentity(&problem);
    if (!identity) return problem;

    // Deepest first, so each signature covers the finished code inside it.
    NSMutableArray<NSString *> *libraries = [NSMutableArray new], *bundles = [NSMutableArray new];
    for (NSString *path in [NSFileManager.defaultManager enumeratorAtPath:app]) {
        NSString *extension = path.pathExtension;
        if ([extension isEqualToString:@"appex"]) [bundles addObject:path];
        else if ([extension isEqualToString:@"framework"] || ([extension isEqualToString:@"dylib"] && ![path containsString:@".framework/"])) [libraries addObject:path];
    }
    NSComparator deepestFirst = ^NSComparisonResult(NSString *a, NSString *b) { return [@(b.pathComponents.count) compare:@(a.pathComponents.count)]; };
    [libraries sortUsingComparator:deepestFirst];
    [bundles sortUsingComparator:deepestFirst];
    for (NSString *library in libraries) {
        NSString *error = XLSignOne([app stringByAppendingPathComponent:library], identity, nil, nil);
        if (error) return error;
    }
    for (NSString *bundle in [bundles arrayByAddingObject:@""]) {
        NSString *path = [app stringByAppendingPathComponent:bundle];
        NSDictionary *entitlements = XLProfileEntitlements(path);
        if (!entitlements) return [NSString stringWithFormat:@"%@ has no profile.", path.lastPathComponent];
        NSString *error = XLSignOne(path, identity, entitlements, nil);
        if (error) return error;
    }
    return nil;
}
