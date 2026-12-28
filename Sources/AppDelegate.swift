import UIKit
import UserNotifications

/// Notifications from apps inside XLauncher are XLauncher's to iOS. Guest/Notifications.m tags each with its app,
/// so a tap opens that app. They show even while XLauncher is in front, since the switcher's apps run inside it.
@MainActor final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        InstallSignal.start()
        Launcher.updateHomeIcons()
        Agent.shared.start()
        OpenAppsActivity.start() // not in LauncherView: an icon can open an app's card without ever showing that
        UNUserNotificationCenter.current().delegate = self
        Updater.registerBackgroundCheck()
        // iOS keeps the delegate of a window it saw before. Up to 1.2.0 that was SwiftUI's own, which stays black here.
        NotificationCenter.default.addObserver(self, selector: #selector(connected), name: UIScene.willConnectNotification, object: nil)
        // Not applicationDidEnterBackground: iOS does not call that in an app with windows of its own.
        NotificationCenter.default.addObserver(self, selector: #selector(leftScreen), name: UIApplication.didEnterBackgroundNotification, object: nil)
        return true
    }

    @objc private func connected(_ note: Notification) {
        guard let scene = note.object as? UIWindowScene, scene.session.role == .windowApplication,
              !(scene.delegate is LauncherScene), !(scene.delegate is CardScene) else { return }
        let delegate = LauncherScene()
        scene.delegate = delegate
        replaced = delegate // in case the scene does not keep it
        delegate.show(in: scene)
    }

    /// iOS pauses the open apps together with XLauncher. A real app gets a few seconds to finish saving first; one that
    /// is paused while it writes to a database is even stopped by iOS (0xDEAD10CC, seen with Spotify).
    @objc private func leftScreen() {
        let application = UIApplication.shared
        OpenAppsActivity.leftScreen()
        guard !Switcher.shared.openIDs.isEmpty else { return }
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { application.endBackgroundTask(task) }
        task = application.beginBackgroundTask(expirationHandler: end)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: end)
    }

    private var replaced: LauncherScene?

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = Cards.claim(session) ? CardScene.self : LauncherScene.self }
        return configuration
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sessions: Set<UISceneSession>) {
        sessions.forEach { Cards.discarded($0.persistentIdentifier) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.userInfo[JIT.notificationKey] != nil ? [] : [.banner, .list, .sound]
    }

    /// Not the async version: that one finishes off the main thread, and UIKit stops the app for it ("Call must be made on main thread").
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let isUpdate = info["XLauncherUpdate"] != nil, request = info[Agent.notificationKey] as? String, app = info["XLauncherApp"] as? String
        nonisolated(unsafe) let done = done
        DispatchQueue.main.async {
            if isUpdate { Updater.shared.showsUpdate = true } else if let request {
                // At a start the window first gets XLauncher or its app (Cards.appeared), which would remove this one.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Agent.shared.show(request) }
            } else if let app { Launcher.shared.open(AppLink.url(opening: app)) }
            done()
        }
    }
}
