#import "XLHelper.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <poll.h>
#import <unistd.h>

extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);

@interface NSExtension : NSObject
+ (instancetype)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *))callback;
- (void)setRequestCancellationBlock:(void (^)(NSUUID *uuid, NSError *error))callback;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *uuid))callback;
@end

@interface NSUserDefaults (LiveContainer)
+ (NSBundle *)lcMainBundle;
@end

BOOL XLIsDebugged(void) {
    uint32_t flags = 0;
    return csops(getpid(), 0, &flags, sizeof flags) == 0 && (flags & 0x10000000); // CS_DEBUGGED
}

static BOOL hasAddress(const char *interface, BOOL countsIPv6) {
    struct ifaddrs *first;
    if (getifaddrs(&first) != 0) return YES;
    BOOL found = NO;
    for (struct ifaddrs *entry = first; entry && !found; entry = entry->ifa_next)
        found = !strcmp(entry->ifa_name, interface) && entry->ifa_addr && (entry->ifa_flags & IFF_RUNNING)
            && (entry->ifa_addr->sa_family == AF_INET || (countsIPv6 && entry->ifa_addr->sa_family == AF_INET6));
    freeifaddrs(first);
    return found;
}

BOOL XLIsOnWiFi(void) { return hasAddress("en0", NO); }
BOOL XLHasMobileData(void) { return hasAddress("pdp_ip0", YES); } // many carriers give only IPv6

// The interfaces show that a VPN is on, not that it loops back. So call ourselves through it.
BOOL XLHasLoopbackVPN(void) {
    int listener = socket(AF_INET, SOCK_STREAM, 0), caller = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET};
    socklen_t length = sizeof address;
    BOOL arrived = NO;
    if (listener >= 0 && caller >= 0 && !bind(listener, (struct sockaddr *)&address, length) && !listen(listener, 1)
        && !getsockname(listener, (struct sockaddr *)&address, &length)) {
        address.sin_addr.s_addr = inet_addr("10.7.0.1");
        fcntl(caller, F_SETFL, O_NONBLOCK);
        struct pollfd incoming = {.fd = listener, .events = POLLIN};
        arrived = (!connect(caller, (struct sockaddr *)&address, length) || errno == EINPROGRESS) && poll(&incoming, 1, 500) > 0;
    }
    if (listener >= 0) close(listener);
    if (caller >= 0) close(caller);
    return arrived;
}

@interface XLHelperSession : NSObject <NSXPCListenerDelegate, XLHelperHost>
@property(nonatomic) NSXPCListener *listener;
@property(nonatomic) NSXPCConnection *connection;
@property(nonatomic) NSExtension *extension;
@property(nonatomic, copy) void (^onProgress)(NSString *);
@property(nonatomic, copy) void (^onFinish)(NSString *);
@end

static NSMutableSet<XLHelperSession *> *sessions; // keeps running sessions alive

@implementation XLHelperSession
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(XLHelperHost)];
    connection.exportedObject = self;
    self.connection = connection;
    [connection activate];
    return YES;
}

- (void)progress:(NSString *)text { self.onProgress(text); }

- (void)finishedWithError:(NSString *)error {
    void (^finish)(NSString *);
    @synchronized(self) { finish = self.onFinish; self.onFinish = nil; }
    if (!finish) return;
    finish(error);
    self.extension = nil;
    [self.listener invalidate];
    @synchronized(XLHelperSession.class) { [sessions removeObject:self]; }
}

- (void)start:(NSDictionary *)request {
    // Inside an IPA app, mainBundle is that app; LiveContainer keeps the real one.
    NSBundle *bundle = ([NSUserDefaults respondsToSelector:@selector(lcMainBundle)] ? NSUserDefaults.lcMainBundle : nil) ?: NSBundle.mainBundle;
    NSBundle *helper = [NSBundle bundleWithPath:[bundle.bundlePath stringByAppendingPathComponent:@"PlugIns/LiveProcess.appex"]];
    NSError *error;
    self.extension = helper ? [NSClassFromString(@"NSExtension") extensionWithIdentifier:helper.bundleIdentifier error:&error] : nil;
    if (!self.extension) {
        [self finishedWithError:[NSString stringWithFormat:@"Helper not available: %@", error.localizedDescription ?: @"LiveProcess is missing"]];
        return;
    }
    self.listener = [NSXPCListener anonymousListener];
    self.listener.delegate = self;
    [self.listener activate];

    NSMutableDictionary *info = [request mutableCopy];
    info[@"customPayloadDylib"] = [bundle.bundlePath stringByAppendingPathComponent:@"Frameworks/XLDebugger.dylib"];
    info[@"customPayloadEntry"] = @"XLDebuggerMain";
    info[@"endpoint"] = self.listener.endpoint;
    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = info;
    __weak typeof(self) weakSelf = self; // `sessions` keeps it alive
    [self.extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        [weakSelf finishedWithError:[NSString stringWithFormat:@"Helper stopped: %@", error.localizedDescription]];
    }];
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) { [weakSelf finishedWithError:@"Helper stopped unexpectedly"]; }];
    [self.extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        if (!identifier) [self finishedWithError:@"Helper did not start"];
    }];
}
@end

void XLRunHelper(NSDictionary *request, void (^progress)(NSString *), void (^finished)(NSString *)) {
    XLHelperSession *session = [XLHelperSession new];
    session.onProgress = progress;
    session.onFinish = finished;
    @synchronized(XLHelperSession.class) {
        if (!sessions) sessions = [NSMutableSet new];
        [sessions addObject:session];
    }
    [session start:request];
}
