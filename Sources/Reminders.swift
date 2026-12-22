import UserNotifications

/// iPhone notifications 3, 2 and 1 days before the apps stop opening.
@MainActor enum Reminders {
    /// False when they could not be turned on.
    static func set(_ on: Bool, expires: Date?) async -> Bool {
        let center = UNUserNotificationCenter.current()
        // Only XLauncher's own: apps inside it post as XLauncher too.
        center.removePendingNotificationRequests(withIdentifiers: (1...3).map { "renew-\($0)" })
        guard on else { return true }
        guard let expires, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        for days in 1...3 { schedule(days: days, expires: expires) }
        return true
    }

    private static func schedule(days: Int, expires: Date) {
        let wait = expires.timeIntervalSinceNow - Double(days) * 86400
        guard wait > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Renew XLauncher"
        content.body = "Expires \(expires.formatted(date: .abbreviated, time: .shortened)). Plug the iPhone into your PC. Already renewed? Open XLauncher once."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "renew-\(days)", content: content,
                                  trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)),
            withCompletionHandler: nil)
    }
}
