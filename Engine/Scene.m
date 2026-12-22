#import "Scene.h"
#import <dlfcn.h>

// Declared here and looked up at run time, like in Engine.m. See LiveContainer's MultitaskAppWindow.swift.
@interface XLSceneSettings : NSObject
@property UIEdgeInsets peripheryInsets, safeAreaInsetsPortrait;
@property UIDeviceOrientation deviceOrientation;
@property NSInteger interruptionPolicy;
@property(getter=isForeground) BOOL foreground; // iOS has no plain "foreground" getter
- (void)setInterfaceOrientation:(UIInterfaceOrientation)orientation;
- (void)setFrame:(CGRect)frame;
@end
@interface XLFBScene : NSObject
@property(readonly) XLSceneSettings *settings;
- (void)updateSettings:(id)settings withTransitionContext:(id)context completion:(id)completion;
@end
@interface UIScene (XLPrivate)
- (XLFBScene *)_FBSScene;
@end
@interface XLPresenter : NSObject
@property(readonly) XLFBScene *scene;
@end
@interface AppSceneViewController : UIViewController
@property int pid;
@property UIView *contentView;
@property XLPresenter *presenter;
- (instancetype)initWithBundleId:(NSString *)bundleId dataUUID:(NSString *)dataUUID delegate:(id)delegate;
- (void)updateSettingsWithBlock:(void (^)(XLSceneSettings *settings))block;
- (void)terminate;
@end

@implementation XLScene {
    AppSceneViewController *_scene;
}

- (instancetype)initWithApp:(NSString *)folder container:(NSString *)container {
    if (!(self = [super init])) return nil;
    dlopen("@executable_path/Frameworks/LCInterface.framework/LiveContainerSwiftUI", RTLD_LAZY);
    _scene = [[NSClassFromString(@"AppSceneViewController") alloc] initWithBundleId:folder dataUUID:container delegate:self];
    _foreground = YES;
    return _scene ? self : nil;
}

- (UIViewController *)controller { return _scene; }
- (int)pid { return _scene.pid; }
- (void)terminate { [_scene terminate]; }

- (void)setForeground:(BOOL)foreground {
    if (_foreground == foreground) return;
    _foreground = foreground;
    // Straight to the scene: on iOS 27 AppSceneViewController's updateSettingsWithBlock only applies the frame.
    XLFBScene *scene = _scene.presenter.scene;
    XLSceneSettings *settings = [scene.settings mutableCopy];
    if (!settings) return; // not started yet: didUpdateFromSettings applies it
    settings.foreground = foreground;
    [scene updateSettings:settings withTransitionContext:nil completion:nil];
}

// Called by AppSceneViewController
- (void)appSceneVCAppDidExit:(AppSceneViewController *)scene {
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.onExit) self.onExit(); });
}

- (void)appSceneVC:(AppSceneViewController *)scene didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (error) { if (self.onError) self.onError(error.localizedDescription); }
        else if (self.onStart) self.onStart();
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)scene {
    [scene updateSettingsWithBlock:^(XLSceneSettings *settings) {
        // iOS's own margins for every orientation. The window's current ones can still be from before the screen turned,
        // and games such as Terraria read them only once, as they start.
        UIWindowScene *window = scene.view.window.windowScene;
        id own = [window respondsToSelector:@selector(_FBSScene)] ? window._FBSScene.settings : nil;
        for (NSString *margins in @[@"peripheryInsets", @"safeAreaInsetsPortrait", @"safeAreaInsetsPortraitUpsideDown", @"safeAreaInsetsLandscapeLeft", @"safeAreaInsetsLandscapeRight"]) {
            if (![own respondsToSelector:NSSelectorFromString(margins)]) continue;
            [(id)settings setValue:[own valueForKey:margins] forKey:margins];
        }
        UIInterfaceOrientation orientation = scene.view.window.windowScene.effectiveGeometry.interfaceOrientation;
        CGSize size = scene.view.bounds.size;
        settings.deviceOrientation = (UIDeviceOrientation)orientation; // same numbers by design; the device may lie flat
        [settings setInterfaceOrientation:orientation];
        // The scene's frame is always in portrait terms, like LiveContainer's MultitaskAppWindow.
        [settings setFrame:UIInterfaceOrientationIsLandscape(orientation) ? CGRectMake(0, 0, size.height, size.width) : CGRectMake(0, 0, size.width, size.height)];
    }];
    scene.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
}

- (void)appSceneVC:(AppSceneViewController *)scene didUpdateFromSettings:(XLSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)type {
    settings.interruptionPolicy = 0;
    // XLauncher's own changes come through here too; an app that is not on screen stays in the background.
    settings.foreground = settings.foreground && self.foreground;
    [scene.presenter.scene updateSettings:settings withTransitionContext:context completion:nil];
}
@end
