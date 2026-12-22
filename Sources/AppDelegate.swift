import UIKit
import UserNotifications

/// Notifications from apps inside XLauncher are XLauncher's to iOS. Guest/Notifications.m tags each with its app,
/// so a tap opens that app. They show even while XLauncher is in front, since the switcher's apps run inside it.
@MainActor @Observable final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The link of the app whose notification was tapped, until LauncherView opens it.
    var tapped: URL?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Updater.registerBackgroundCheck()
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.userInfo["XLauncherUpdate"] != nil {
            await MainActor.run { Updater.shared.showsUpdate = true }
            return
        }
        guard let app = response.notification.request.content.userInfo["XLauncherApp"] as? String else { return }
        await MainActor.run { tapped = AppLink.url(opening: app) }
    }
}
