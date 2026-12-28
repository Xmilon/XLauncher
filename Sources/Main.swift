import SwiftUI

/// LiveContainer's startup code loads this library instead of its own interface and calls main.
@_cdecl("main") public func xlauncherMain() -> Int32 {
    if LiveContainer.takeInterfaceRequest(), let interface = LiveContainer.interfaceMain() {
        LiveContainer.addBackButton()
        return interface()
    }
    // Not SwiftUI's App: that would put LauncherView into the windows of open apps too (Cards.swift).
    return UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
}

/// XLauncher's own window.
final class LauncherScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        if Cards.takeOver(scene, for: options.urlContexts.lazy.compactMap { AppLink.app(in: $0.url) }.first) { return }
        show(in: scene)
        options.urlContexts.forEach { Launcher.shared.open($0.url) }
    }

    func show(in scene: UIWindowScene) {
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: LauncherView())
        window.makeKeyAndVisible()
        self.window = window
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { contexts.forEach { Launcher.shared.open($0.url) } }
    func sceneWillEnterForeground(_ scene: UIScene) {
        if let scene = scene as? UIWindowScene, Cards.isCard(scene.session) { Cards.appeared(scene) } else { Cards.launcherAppeared(in: scene) }
    }
    func sceneDidBecomeActive(_ scene: UIScene) { Task { await Launcher.shared.activate() } }
}
