// A small button above IPA apps and LiveContainer's interface that returns to XLauncher.
#import "Guest.h"
@import ObjectiveC;

@interface XLBackWindow : UIWindow
@end

static NSMutableArray<UIView *> *overlays; // main thread only: views above the app that take their own touches

@interface XLBackController : UIViewController
@property(nonatomic) UIButton *button;
/// With Side swipe chosen in XLauncher (Sources/Switcher.swift writes the file): a swipe from the side instead of the button.
@property(nonatomic) UIView *edge;
@property(nonatomic) UIImageView *bubble;
@end

/// LiveContainer restarts the process, without an app selected.
static void XLReturn(void) {
    SEL launch = NSSelectorFromString(@"launchToGuestAppWithURL:");
    Class utils = NSClassFromString(@"LCSharedUtils");
    if (![utils respondsToSelector:launch]) return;
    ((BOOL (*)(Class, SEL, NSURL *))objc_msgSend)(utils, launch, [NSURL URLWithString:@"livecontainer://livecontainer-launch?bundle-name=ui"]);
}

@implementation XLBackWindow
// Every touch outside the button belongs to the app below, except while the question is shown.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    XLBackController *controller = (XLBackController *)self.rootViewController;
    if (controller.presentedViewController) return hit;
    // An open menu is in this window too, but outside the controller's view.
    for (UIView *overlay in overlays) if ([hit isDescendantOfView:overlay]) return hit;
    BOOL ours = [hit isDescendantOfView:controller.button] || [hit isDescendantOfView:controller.edge];
    return hit == self || ([hit isDescendantOfView:controller.view] && !ours) ? nil : hit;
}
- (BOOL)canBecomeKeyWindow { return self.rootViewController.presentedViewController != nil; }
@end

@implementation XLBackController
- (void)viewDidLoad {
    [super viewDidLoad];
    UIButtonConfiguration *style = UIButtonConfiguration.glassButtonConfiguration;
    style.image = [UIImage systemImageNamed:@"square.grid.2x2.fill"];
    style.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    self.button = [UIButton buttonWithConfiguration:style primaryAction:nil];
    self.button.menu = [UIMenu menuWithTitle:@"This closes the app. Save first." children:@[
        [UIAction actionWithTitle:@"Return to XLauncher" image:[UIImage systemImageNamed:@"square.grid.2x2.fill"] identifier:nil handler:^(UIAction *action) { XLReturn(); }],
        [UIAction actionWithTitle:@"Close" image:[UIImage systemImageNamed:@"xmark"] identifier:nil handler:^(UIAction *action) {}], // choosing anything closes the menu
    ]];
    self.button.showsMenuAsPrimaryAction = YES;
    self.button.accessibilityLabel = @"Return to XLauncher";
    self.button.alpha = 0.6;
    self.button.bounds = CGRectMake(0, 0, 44, 44);
    [self.button addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    [self.view addSubview:self.button];

    self.edge = [UIView new];
    [self.edge addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(swipe:)]];
    self.bubble = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"square.grid.2x2.fill"]];
    self.bubble.frame = CGRectMake(0, 0, 48, 48);
    self.bubble.contentMode = UIViewContentModeCenter;
    self.bubble.tintColor = UIColor.whiteColor;
    self.bubble.backgroundColor = UIColor.systemIndigoColor;
    self.bubble.layer.cornerRadius = 24;
    self.bubble.clipsToBounds = YES;
    self.bubble.alpha = 0;
    [self.view addSubview:self.edge];
    [self.view addSubview:self.bubble];
    BOOL swipes = [NSFileManager.defaultManager fileExistsAtPath:[XLSharedFolder() stringByAppendingPathComponent:@"swipe-for-apps"]];
    self.button.hidden = swipes;
    self.edge.hidden = !swipes;
    self.edge.isAccessibilityElement = YES;
    self.edge.accessibilityLabel = @"Return to XLauncher";
    self.edge.accessibilityTraits = UIAccessibilityTraitButton;
    [self.edge addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tappedEdge)]];
}

- (void)tappedEdge { if (UIAccessibilityIsVoiceOverRunning()) [self ask]; }

/// The side with the USB port when the phone lies sideways; upright the right, as the left is for going back in an app.
- (BOOL)edgeIsLeft { return self.view.window.windowScene.effectiveGeometry.interfaceOrientation == UIInterfaceOrientationLandscapeLeft; }

- (void)swipe:(UIPanGestureRecognizer *)pan {
    CGFloat inward = self.edgeIsLeft ? 1 : -1;
    CGFloat pull = MIN(MAX([pan translationInView:self.view].x * inward, 0), 90);
    if (pan.state == UIGestureRecognizerStateChanged) {
        self.bubble.alpha = pull > 45 ? 1 : pull / 90;
        CGFloat x = self.edgeIsLeft ? pull - 24 : CGRectGetWidth(self.view.bounds) + 24 - pull;
        self.bubble.center = CGPointMake(x, [pan locationInView:self.view].y);
        return;
    }
    if (pan.state < UIGestureRecognizerStateEnded) return;
    [UIView animateWithDuration:0.2 animations:^{ self.bubble.alpha = 0; }];
    if (pan.state != UIGestureRecognizerStateEnded || (pull <= 45 && [pan velocityInView:self.view].x * inward <= 400)) return;
    [self ask];
}

- (void)ask {
    XLAsk(@"square.grid.2x2.fill", @"Return to XLauncher?", @"This closes the app. Save first.", @"Stay", @"Return", ^(BOOL yes) { if (yes) XLReturn(); });
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.edge.frame = CGRectMake(self.edgeIsLeft ? 0 : CGRectGetWidth(self.view.bounds) - 16, 0, 16, CGRectGetHeight(self.view.bounds));
    if (CGPointEqualToPoint(self.button.center, CGPointZero)) self.button.center = CGPointMake(0, CGRectGetMaxY(self.view.bounds) - self.view.safeAreaInsets.bottom - 90); // bottom left, above a tab bar
    [self keepOnScreen];
}

- (void)keepOnScreen {
    CGRect area = CGRectInset(UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets), 26, 26);
    CGPoint center = self.button.center;
    self.button.center = CGPointMake(MIN(MAX(center.x, CGRectGetMinX(area)), CGRectGetMaxX(area)),
                                     MIN(MAX(center.y, CGRectGetMinY(area)), CGRectGetMaxY(area)));
}

- (void)drag:(UIPanGestureRecognizer *)gesture {
    CGPoint move = [gesture translationInView:self.view];
    self.button.center = CGPointMake(self.button.center.x + move.x, self.button.center.y + move.y);
    [gesture setTranslation:CGPointZero inView:self.view];
    [self keepOnScreen];
}

// The topmost window decides these, so answer what the app below would.
- (UIViewController *)appController {
    for (UIWindow *window in self.view.window.windowScene.windows)
        if (window != self.view.window && !window.hidden && window.rootViewController) return window.rootViewController;
    return nil;
}
- (BOOL)prefersStatusBarHidden { return [self appController].prefersStatusBarHidden; }
- (BOOL)prefersHomeIndicatorAutoHidden { return [self appController].prefersHomeIndicatorAutoHidden; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *app = [self appController];
    return app ? app.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}
@end

@interface NSUserDefaults (LiveContainer)
+ (NSDictionary *)guestAppInfo;
@end

static XLBackWindow *backWindow;
static NSMutableArray<void (^)(void)> *untilReady; // main thread only: work that needs the window

static void whenReady(void (^work)(void)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (backWindow) { work(); return; }
        if (!untilReady) untilReady = [NSMutableArray new];
        [untilReady addObject:work];
    });
}

NSString *XLSharedFolder(void) {
    const char *home = getenv("LC_HOME_PATH");
    return [(home ? @(home) : NSHomeDirectory()) stringByAppendingPathComponent:@"Library/XLauncher"];
}

NSString *XLGuestID(void) {
    if (![NSUserDefaults respondsToSelector:@selector(guestAppInfo)] || !NSUserDefaults.guestAppInfo) return nil;
    return NSBundle.mainBundle.bundlePath.lastPathComponent;
}

NSString *XLGuestName(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    return info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"This app";
}

/// A card in the middle of the screen, in XLauncher's style rather than a plain system alert.
@interface XLQuestion : UIViewController
@property(nonatomic) UIView *card;
@end

@implementation XLQuestion
- (instancetype)initWithSymbol:(NSString *)symbol title:(NSString *)title message:(NSString *)message no:(NSString *)no yes:(NSString *)yes then:(void (^)(BOOL))then {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];

    UIVisualEffect *material = NSClassFromString(@"UIGlassEffect") ? [NSClassFromString(@"UIGlassEffect") new] : [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:material];
    card.layer.cornerRadius = 30;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    card.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.card = card;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold]]];
    icon.contentMode = UIViewContentModeCenter;
    icon.tintColor = UIColor.whiteColor;
    icon.backgroundColor = UIColor.systemIndigoColor;
    icon.layer.cornerRadius = 26;
    icon.clipsToBounds = YES;

    UILabel *heading = [UILabel new];
    heading.text = title;
    heading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle3];
    heading.font = [UIFont fontWithDescriptor:[heading.font.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold] size:0];
    UILabel *detail = [UILabel new];
    detail.text = message;
    detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    detail.textColor = UIColor.secondaryLabelColor;
    for (UILabel *label in @[heading, detail]) {
        label.numberOfLines = 0;
        label.textAlignment = NSTextAlignmentCenter;
        label.adjustsFontForContentSizeCategory = YES;
    }

    UIButton * (^choice)(NSString *, BOOL) = ^(NSString *text, BOOL main) {
        UIButtonConfiguration *style = main ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
        style.title = text;
        style.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        style.baseBackgroundColor = main ? UIColor.systemIndigoColor : nil;
        style.baseForegroundColor = UIColor.whiteColor;
        style.contentInsets = NSDirectionalEdgeInsetsMake(13, 12, 13, 12);
        __weak XLQuestion *weak = self;
        UIButton *button = [UIButton buttonWithConfiguration:style primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            [weak.presentingViewController dismissViewControllerAnimated:YES completion:^{ then(main); }];
        }]];
        return button;
    };
    UIStackView *choices = [[UIStackView alloc] initWithArrangedSubviews:@[choice(no, NO), choice(yes, YES)]];
    choices.spacing = 10;
    choices.distribution = UIStackViewDistributionFillEqually;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, heading, detail, choices]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    [stack setCustomSpacing:14 afterView:icon];
    [stack setCustomSpacing:20 afterView:detail];
    [card.contentView addSubview:stack];
    [self.view addSubview:card];
    for (UIView *view in @[card, stack, icon, choices]) view.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:52], [icon.heightAnchor constraintEqualToConstant:52],
        [choices.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [stack.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:24], [stack.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor constant:-18],
        [stack.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor constant:18], [stack.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-18],
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor], [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:310],
        [card.heightAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.heightAnchor],
    ]];
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.card.transform = CGAffineTransformMakeScale(0.9, 0.9);
    [self.transitionCoordinator animateAlongsideTransition:^(id context) { self.card.transform = CGAffineTransformIdentity; } completion:nil];
}

// Answer what the app below wants, as the window under it does.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return self.presentingViewController.supportedInterfaceOrientations; }
@end

void XLAsk(NSString *symbol, NSString *title, NSString *message, NSString *no, NSString *yes, void (^then)(BOOL yes)) {
    whenReady(^{
        UIViewController *top = backWindow.rootViewController;
        backWindow.hidden = NO;
        while (top.presentedViewController) top = top.presentedViewController;
        [top presentViewController:[[XLQuestion alloc] initWithSymbol:symbol title:title message:message no:no yes:yes then:then] animated:YES completion:nil];
    });
}

void XLShowToast(NSString *text) {
    whenReady(^{
        UILabel *label = [UILabel new];
        label.text = text;
        label.numberOfLines = 0;
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        UIVisualEffectView *bubble = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial]];
        bubble.layer.cornerRadius = 18;
        bubble.clipsToBounds = YES;
        label.translatesAutoresizingMaskIntoConstraints = bubble.translatesAutoresizingMaskIntoConstraints = NO;
        [bubble.contentView addSubview:label];
        UIView *view = backWindow.rootViewController.view;
        [view addSubview:bubble];
        [NSLayoutConstraint activateConstraints:@[
            [label.topAnchor constraintEqualToAnchor:bubble.topAnchor constant:9], [label.bottomAnchor constraintEqualToAnchor:bubble.bottomAnchor constant:-9],
            [label.leadingAnchor constraintEqualToAnchor:bubble.leadingAnchor constant:16], [label.trailingAnchor constraintEqualToAnchor:bubble.trailingAnchor constant:-16],
            [bubble.topAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.topAnchor constant:8], [bubble.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
            [bubble.widthAnchor constraintLessThanOrEqualToAnchor:view.widthAnchor constant:-48],
        ]];
        [UIView animateWithDuration:0.4 delay:3 options:0 animations:^{ bubble.alpha = 0; } completion:^(BOOL done) { [bubble removeFromSuperview]; }];
    });
}

void XLAddOverlay(UIView *view) {
    whenReady(^{
        if (!overlays) overlays = [NSMutableArray new];
        [overlays addObject:view];
        [backWindow.rootViewController.view addSubview:view];
    });
}

__attribute__((constructor)) static void XLInstallBackButton(void) {
    // In the switcher's helper process the window is only for prompts; the switcher has its own button.
    SEL helper = NSSelectorFromString(@"isLiveProcess");
    BOOL inSwitcher = [NSUserDefaults respondsToSelector:helper] && ((BOOL (*)(Class, SEL))objc_msgSend)(NSUserDefaults.class, helper);
    [NSNotificationCenter.defaultCenter addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if (backWindow || ![note.object isKindOfClass:UIWindowScene.class]) return;
        backWindow = [[XLBackWindow alloc] initWithWindowScene:note.object];
        backWindow.windowLevel = UIWindowLevelAlert + 1;
        backWindow.backgroundColor = UIColor.clearColor;
        backWindow.rootViewController = [XLBackController new];
        backWindow.hidden = NO;
        if (inSwitcher) {
            ((XLBackController *)backWindow.rootViewController).button.hidden = YES;
            ((XLBackController *)backWindow.rootViewController).edge.hidden = YES;
        }
        static id turned; // lying the other way round keeps the size, so iOS asks for no new layout
        turned = [NSNotificationCenter.defaultCenter addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            [backWindow.rootViewController.view setNeedsLayout];
        }];
        for (void (^work)(void) in untilReady) work();
        untilReady = nil;
    }];
}
