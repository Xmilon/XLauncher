@import UIKit;

NS_ASSUME_NONNULL_BEGIN

/// An IPA app running in LiveContainer's helper process and shown in a view here, so several can stay open.
@interface XLScene : NSObject
@property(nonatomic, readonly) UIViewController *controller;
@property(nonatomic, readonly) int pid;
/// Only the app on screen is in the foreground: a background app gives up its keyboard, like on iOS.
@property(nonatomic) BOOL foreground;
@property(nonatomic, copy, nullable) void (^onExit)(void);
@property(nonatomic, copy, nullable) void (^onError)(NSString *message);
/// The app's process exists, so pid is known; its own code may not have started yet.
@property(nonatomic, copy, nullable) void (^onStart)(void);
/// Nil when the helper is missing.
- (nullable instancetype)initWithApp:(NSString *)folder container:(NSString *)container;
- (void)terminate;
@end

NS_ASSUME_NONNULL_END
