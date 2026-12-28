import Network
import UIKit
import UserNotifications

/// JIT needs a debugger. Ours runs in LiveContainer's helper process (Debugger/) and reaches iOS's debug service
/// through a loopback VPN, with a pairing file made once on a computer.
enum JIT {
    static let pairingFile = sharedFolder.appending(path: "pairing.plist")
    static let clashMi = URL(string: "https://apps.apple.com/app/clash-mi/id6744321968")!
    static let clashMiProfile = URL(string: "clashmi://install-config?url=https%3A%2F%2Fraw.githubusercontent.com%2FStikDebug%2FStikDebug%2Frefs%2Fheads%2Fmain%2Floopback.yaml&name=loopback.yaml")!
    static let clashMiConnect = URL(string: "clashmi://connect")!

    static let pairingTool = URL(string: "https://github.com/jkcoxson/idevice_pair/releases/latest")!

    static func importPairing(_ file: URL) throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: file)
        try PairingFile.check(data)
        try data.write(to: pairingFile, options: .atomic)
    }

    static let log = sharedFolder.appending(path: "jit.log")

    static var isPaired: Bool { FileManager.default.fileExists(atPath: pairingFile.path) }

    static let vpnIsOff = "Clash Mi is off. iOS cards need its VPN."

    static func hasVPN() async -> Bool { await Task.detached { XLHasLoopbackVPN() }.value }

    /// Checks the VPN and pairing, and loads Apple's developer image if this is the first time since the iPhone started.
    static func prepare(progress: @escaping @Sendable (String) -> Void) async throws {
        guard let pairing = try? Data(contentsOf: pairingFile) else {
            throw InstallError("This iPhone is not paired for JIT yet. Settings > JIT shows how.")
        }
        let error: String? = await withCheckedContinuation { continuation in
            XLRunHelper(["mode": "prepare", "pairing": pairing], { @Sendable in progress($0) }, { @Sendable in continuation.resume(returning: $0) })
        }
        if let error { throw InstallError(error + (XLIsOnWiFi() || FileManager.default.fileExists(atPath: mobileDataOff.path) ? "" : mobileDataHint)) }
    }

    /// iOS's debug service turns the loopback VPN away while mobile data is on and Wi-Fi is not joined. So away from Wi-Fi,
    /// the XLauncher JIT shortcut turns Mobile Data off while a JIT app starts, and the app turns it on again with the link
    /// in this file (Guest/JIT.m).
    static let mobileDataOff = sharedFolder.appending(path: "mobile-data-off")
    static let shortcut = URL(string: "https://www.icloud.com/shortcuts/7eda541ff93142a4b89ca6d592d00f92")!
    static let shortcutSafety = "iOS blocks JIT on mobile data, and apps can't switch Mobile Data themselves: only Settings, Control Center and Shortcuts can. This shortcut does just one thing: it turns Mobile Data off for about 5 seconds while a JIT app opens, then back on. It sends nothing anywhere, and you can look inside it or delete it in Shortcuts any time."
    static let mobileDataHint = " Away from Wi-Fi, JIT needs Mobile Data off while the app opens. Settings > JIT shows how XLauncher can do that for you."
    static let automationSteps = "In Shortcuts, make two shortcuts:\n\n1. Tap +, then Automation, then Notification. Choose XLauncher as the app. Tap Add Filter: Title contains Mobile Data off. Then add Set Mobile Data and turn it Off.\n2. The same with Title contains Mobile Data on, and Set Mobile Data turned On.\n\nIn both, tap the arrow next to XLauncher and check that Automation is on and Notify is off."

    /// Until XLauncher starts again, as it does after each JIT app, so a shortcut added meanwhile counts.
    @MainActor private static var shortcutFailed = false

    /// Has Shortcuts turn Mobile Data off and then open next. False on Wi-Fi, when it is off already, or without the shortcut.
    @MainActor static func turnOffMobileData(then next: URL) -> Bool {
        guard !shortcutFailed, !XLIsOnWiFi(), XLHasMobileData(), !FileManager.default.fileExists(atPath: mobileDataOff.path),
              (try? Data(mobileData(on: true, then: URL(string: "livecontainer://xlauncher")!).absoluteString.utf8).write(to: mobileDataOff)) != nil else { return false }
        UIApplication.shared.open(mobileData(on: false, then: next))
        return true
    }

    @MainActor static func turnOnMobileData() {
        guard let link = try? String(contentsOf: mobileDataOff, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: mobileDataOff)
        holdsOff = false
        if link == quiet { restoreQuietly() } else { UIApplication.shared.open(URL(string: link)!) }
    }

    // MARK: Without showing Shortcuts

    /// In mobileDataOff instead of a link: the automations turn Mobile Data on again (also in Guest/JIT.m).
    private static let quiet = "quiet"
    static let notificationKey = "XLauncherMobileData"
    /// Until XLauncher starts again, so the automations are not waited for each time when they are missing.
    @MainActor private static var quietFailed = false
    /// They worked before, so they are there: iOS is only slow now, as after an update, when Shortcuts took 5 seconds.
    private static let quietWorkedKey = "mobileDataQuietWorked"

    /// Since iOS 27 a notification can start an automation, and that shows nothing. So XLauncher sends itself one it never
    /// shows (AppDelegate). True when that turned Mobile Data off: call turnOnMobileData after.
    @MainActor @discardableResult static func turnOffMobileDataQuietly() async -> Bool {
        // Still coming back from the time before: a late "on" would cut into this one.
        for _ in 0..<80 where (restoring != nil || isLeftOff) && !XLHasMobileData() { try? await Task.sleep(for: .seconds(0.05)) }
        // Still off because iOS stopped XLauncher in between, as when its last card is swiped away: turn it on after this.
        let isStillOff = isLeftOff && !XLHasMobileData()
        if isLeftOff { try? FileManager.default.removeItem(at: mobileDataOff) } // from before the stop
        guard #available(iOS 27, *), !quietFailed, !XLIsOnWiFi(), XLHasMobileData() || isStillOff, !FileManager.default.fileExists(atPath: mobileDataOff.path),
              (try? Data(quiet.utf8).write(to: mobileDataOff)) != nil else { return false }
        restoring?.cancel()
        restoring = nil
        stayAwake()
        UserDefaults.standard.set(Date.now, forKey: owedKey)
        holdsOff = true
        // iOS delivers these even when XLauncher is paused or gone by then, so Mobile Data never stays off.
        for (id, delay) in later { await notify("Mobile Data on", id: id, after: delay) }
        if isStillOff { return true }
        await notify("Mobile Data off")
        let worked = UserDefaults.standard.bool(forKey: quietWorkedKey)
        if await isOffMobileData(within: worked ? 9 : 4) {
            UserDefaults.standard.set(true, forKey: quietWorkedKey)
            return true
        }
        quietFailed = !worked
        holdsOff = false
        UserDefaults.standard.removeObject(forKey: quietWorkedKey) // the user may have removed them
        // In case it was only slow, and then goes off after this: the later ones stay.
        try? FileManager.default.removeItem(at: mobileDataOff)
        await notify("Mobile Data on")
        mayRest()
        return false
    }

    /// When XLauncher turned Mobile Data off, until it is back. Outlives XLauncher; after a minute the later notifications have done it.
    private static let owedKey = "mobileDataOwed"
    /// From turning it off until turnOnMobileData: a JIT app's new card and its debugger share one time off.
    @MainActor private static var holdsOff = false
    @MainActor private static var isLeftOff: Bool {
        !holdsOff && (UserDefaults.standard.object(forKey: owedKey) as? Date).map { $0 > .now - 60 && $0 <= .now } ?? false
    }

    private static let later: KeyValuePairs = [notificationKey + "Later": 20.0, notificationKey + "Last": 45.0]
    @MainActor private static var restoring: Task<Void, Never>?
    @MainActor private static var awake = UIBackgroundTaskIdentifier.invalid

    /// Asks until Mobile Data is really back: an automation can miss a notification that comes right after another.
    @MainActor private static func restoreQuietly() {
        restoring?.cancel()
        restoring = Task {
            for _ in 0..<6 {
                await notify("Mobile Data on")
                // It takes up to 2.5 seconds. Asking again sooner lands on top of the next "off".
                for _ in 0..<60 where !XLHasMobileData() && !Task.isCancelled { try? await Task.sleep(for: .seconds(0.05)) }
                if !XLHasMobileData(), !Task.isCancelled { continue }
                try? await Task.sleep(for: .seconds(1.5)) // the "off" before may still be at work
                if Task.isCancelled { return }
                guard XLHasMobileData() else { continue }
                let center = UNUserNotificationCenter.current(), ids = later.map(\.key)
                center.removePendingNotificationRequests(withIdentifiers: ids)
                let shown = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(notificationKey) }
                center.removeDeliveredNotifications(withIdentifiers: shown)
                UserDefaults.standard.removeObject(forKey: owedKey)
                break
            }
            restoring = nil
            mayRest()
        }
    }

    /// iOS pauses XLauncher soon after the user leaves it, which would hold up turning Mobile Data on.
    @MainActor private static func stayAwake() {
        mayRest()
        awake = UIApplication.shared.beginBackgroundTask { mayRest() }
    }

    @MainActor private static func mayRest() {
        guard awake != .invalid else { return }
        UIApplication.shared.endBackgroundTask(awake)
        awake = .invalid
    }

    /// iOS counts the loopback VPN as mobile for a moment after Mobile Data went off, and turns it away until then.
    private static func isOffMobileData(within seconds: Double) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await path in NWPathMonitor() where !path.usesInterfaceType(.cellular) {
                    try? await Task.sleep(for: .seconds(0.3)) // the VPN app follows a little later
                    return !Task.isCancelled
                }
                return false
            }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return false }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    /// A new ID each time: the automation looks the title up by ID, and right after an "off" with the same ID it still finds
    /// that one, so an "on" turned Mobile Data off again.
    private static func notify(_ title: String, id: String = notificationKey + UUID().uuidString, after delay: Double? = nil) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.userInfo = [notificationKey: true]
        content.interruptionLevel = .passive
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: delay.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }))
    }

    /// Shortcuts adds errorMessage to the x-error link, such as when the shortcut is missing: then Mobile Data did not change.
    @MainActor static func noteShortcutResult(_ link: URL) {
        guard URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "errorMessage" }) == true else { return }
        shortcutFailed = true
        try? FileManager.default.removeItem(at: mobileDataOff)
    }

    private static func mobileData(on: Bool, then next: URL) -> URL {
        let back = next.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return URL(string: "shortcuts://x-callback-url/run-shortcut?name=XLauncher%20JIT&input=text&text=\(on ? 1 : 0)&x-success=\(back)&x-error=\(back)")!
    }

    /// Tells the app that the debugger is coming, so it waits for it as it starts (Guest/JIT.m).
    static func announce(to app: IPAApp, _ on: Bool) throws {
        guard let folder = app.containers.first else { return }
        let marker = folder.appending(path: "Library/XLauncher-jit")
        if on {
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: marker)
        } else { try? FileManager.default.removeItem(at: marker) }
    }

    /// Attaches the debugger to an app that runs in the switcher. The debugger stays until the app has its JIT memory.
    @MainActor static func attach(to pid: Int32, script own: String?) {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try? FileHandle(forWritingTo: log)
        guard let pairing = try? Data(contentsOf: pairingFile),
              let script = own ?? (try? Data(contentsOf: Bundle.main.bundleURL.appending(path: "universal.js")))?.base64EncodedString() else { return }
        XLRunHelper(["mode": "jit", "pid": pid, "pairing": pairing, "script": script], { @Sendable text in
            try? output?.write(contentsOf: Data((text + "\n").utf8))
            // Connected (universal.js): only a new connection needs Mobile Data off. The debugger itself may stay for long.
            if text.hasPrefix("attach_response") { Task { @MainActor in turnOnMobileData() } }
        }, { @Sendable error in
            if let error { try? output?.write(contentsOf: Data("error: \(error)\n".utf8)) }
            Task { @MainActor in turnOnMobileData() }
        })
        // In case an app brings its own script, which may not report that.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { turnOnMobileData() }
    }

    /// Opens the next app without JIT even if it is turned on for it.
    static func skipOnce() throws { try Data().write(to: sharedFolder.appending(path: "skip-jit")) }
}
