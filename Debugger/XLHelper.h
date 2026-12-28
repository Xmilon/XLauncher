// Runs the JIT debugger in LiveContainer's helper process: a process cannot debug itself.
@import Foundation;

NS_ASSUME_NONNULL_BEGIN

@protocol XLHelperHost
- (void)progress:(NSString *)text;
- (void)finishedWithError:(nullable NSString *)error;
@end

/// mode is "prepare" (checks the connection and loads Apple's developer image) or "jit" (needs pid).
/// Calls finished once, on any queue, with nil on success.
void XLRunHelper(NSDictionary<NSString *, id> *request, void (^progress)(NSString *text), void (^finished)(NSString *_Nullable error));

/// Whether a debugger has been attached to this process, which is what allows JIT.
BOOL XLIsDebugged(void);
/// Whether this iPhone is on Wi-Fi.
BOOL XLIsOnWiFi(void);
/// Whether Mobile Data is on and has a connection.
BOOL XLHasMobileData(void);
/// Whether a VPN sends 10.7.0.1 back to this iPhone, as Clash Mi does with loopback.yaml. Waits up to half a second.
BOOL XLHasLoopbackVPN(void);
/// Memory this process uses, in MB (Guest/Memory.m).
unsigned long long XLMemoryUse(void);
/// Percent of one core this process uses now.
double XLProcessorUse(unsigned *_Nullable threads);

NS_ASSUME_NONNULL_END
