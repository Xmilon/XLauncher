import UIKit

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
    static let mobileDataHint = " Away from Wi-Fi, JIT needs Mobile Data off while the app opens. Add the XLauncher JIT shortcut in Settings > JIT, and XLauncher does that for you."

    /// Until XLauncher starts again, as it does after each JIT app, so a shortcut added meanwhile counts.
    @MainActor private static var shortcutFailed = false

    /// Has Shortcuts turn Mobile Data off and then open next. False on Wi-Fi, when it is off already, or without the shortcut.
    @MainActor static func turnOffMobileData(then next: URL) -> Bool {
        guard !shortcutFailed, !XLIsOnWiFi(), !FileManager.default.fileExists(atPath: mobileDataOff.path),
              (try? Data(mobileData(on: true, then: URL(string: "livecontainer://xlauncher")!).absoluteString.utf8).write(to: mobileDataOff)) != nil else { return false }
        UIApplication.shared.open(mobileData(on: false, then: next))
        return true
    }

    @MainActor static func turnOnMobileData() {
        guard let link = try? String(contentsOf: mobileDataOff, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: mobileDataOff)
        UIApplication.shared.open(URL(string: link)!)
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
        }, { @Sendable error in
            if let error { try? output?.write(contentsOf: Data("error: \(error)\n".utf8)) }
        })
        // The debugger reaches iOS within seconds; the app itself cannot see that Mobile Data is off.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { turnOnMobileData() }
    }

    /// Opens the next app without JIT even if it is turned on for it.
    static func skipOnce() throws { try Data().write(to: sharedFolder.appending(path: "skip-jit")) }
}
