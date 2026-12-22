// With Developer on in XLauncher: a stats box over every app, the app's output in a file, and the crash test.
// XLauncher writes Library/XLauncher-developer.plist into the app's data folder (Sources/Developer.swift).
#import "Guest.h"
#import "../Debugger/XLHelper.h"

@interface NSUserDefaults (LiveContainer)
+ (NSDictionary *)guestAppInfo;
+ (bool)isLiveProcess;
@end

static double jitSeconds = -1;

void XLNoteJITSetup(double seconds) { jitSeconds = seconds; }

@interface XLStats : NSObject
@property(nonatomic) UILabel *label;
@property(nonatomic) NSString *title, *settingsFile;
@property(nonatomic) NSInteger frames;
@property(nonatomic) CFTimeInterval since;
@end

@implementation XLStats
- (void)tick:(CADisplayLink *)link {
    self.frames++;
    if (self.since == 0) self.since = link.timestamp;
    CFTimeInterval elapsed = link.timestamp - self.since;
    if (elapsed < 1) return;
    if (![[NSDictionary dictionaryWithContentsOfFile:self.settingsFile][@"stats"] boolValue]) { // turned off in XLauncher
        [link invalidate];
        [self.label removeFromSuperview];
        return;
    }
    unsigned threadCount = 0;
    double cpu = XLProcessorUse(&threadCount);
    NSString *jit = XLIsDebugged() ? @"on" : @"off";
    if (jitSeconds >= 0) jit = [jit stringByAppendingFormat:@" in %.1f s", jitSeconds];
    self.label.text = [NSString stringWithFormat:@" %@ \n %.0f FPS · %llu MB · CPU %.0f%% \n %u threads · JIT %@ ",
                       self.title, self.frames / elapsed, XLMemoryUse(), cpu, threadCount, jit];
    if (CGPointEqualToPoint(self.label.center, CGPointZero) && self.label.superview)
        self.label.center = CGPointMake(130, CGRectGetMaxY(self.label.superview.bounds) - 150); // clear of navigation and tab bars
    // sizeToFit would wrap the lines to the label's old, narrower width.
    self.label.bounds = (CGRect){CGPointZero, [self.label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)]};
    self.frames = 0;
    self.since = link.timestamp;
}

- (void)drag:(UIPanGestureRecognizer *)gesture {
    UIView *view = gesture.view;
    CGPoint move = [gesture translationInView:view.superview];
    CGRect area = view.superview.bounds;
    view.center = CGPointMake(MIN(MAX(view.center.x + move.x, 0), CGRectGetMaxX(area)), MIN(MAX(view.center.y + move.y, 0), CGRectGetMaxY(area)));
    [gesture setTranslation:CGPointZero inView:view.superview];
}
@end

static void showStats(NSString *settingsFile) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static XLStats *stats; // lives as long as the app
        stats = [XLStats new];
        stats.settingsFile = settingsFile;
        stats.title = [NSString stringWithFormat:@"%@ · pid %d · %@", XLGuestName(), getpid(), NSUserDefaults.isLiveProcess ? @"helper" : @"main"];
        UILabel *label = [UILabel new];
        label.numberOfLines = 3;
        label.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold];
        label.textColor = UIColor.whiteColor;
        label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55]; // also catches the touches that drag it
        label.layer.cornerRadius = 8;
        label.layer.borderWidth = 1; // so the box shows on black apps
        label.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.35].CGColor;
        label.clipsToBounds = YES;
        label.userInteractionEnabled = YES;
        label.text = @" … ";
        [label sizeToFit];
        label.center = CGPointZero; // until the first numbers, when the window has its final orientation
        label.autoresizingMask = UIViewAutoresizingFlexibleTopMargin; // stays there when the app turns to landscape
        [label addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:stats action:@selector(drag:)]];
        stats.label = label;
        [[CADisplayLink displayLinkWithTarget:stats selector:@selector(tick:)] addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        XLAddOverlay(label);
    });
}

__attribute__((constructor)) static void XLDeveloper(void) {
    if (!XLGuestID()) return;
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    NSString *file = [library stringByAppendingPathComponent:@"XLauncher-developer.plist"];
    NSMutableDictionary *settings = [NSMutableDictionary dictionaryWithContentsOfFile:file];
    if (!settings) return;

    int output = open([library stringByAppendingPathComponent:@"XLauncher-output.log"].fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (output >= 0) {
        dup2(output, STDOUT_FILENO);
        dup2(output, STDERR_FILENO);
        close(output);
        setvbuf(stdout, NULL, _IOLBF, 0); // a file would otherwise get stdout in blocks, lost in a crash
    }
    if ([settings[@"stats"] boolValue]) showStats(file);
    if ([settings[@"crash"] boolValue]) {
        [settings removeObjectForKey:@"crash"];
        [settings writeToFile:file atomically:YES];
        XLShowToast(@"Crash test: this app crashes in 3 seconds");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ __builtin_trap(); });
    }
}
