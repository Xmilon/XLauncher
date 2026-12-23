import Foundation

/// Why apps in the switcher stopped, with the tweaks they had: shown under Settings > Developer > Logs.
enum Crashes {
    static let folder = sharedFolder.appending(path: "Crashes")
    private static let kept = 20

    /// The message is what the app said as it ended; Guest/Tweaks.m leaves the rest in the app's own folder.
    static func save(_ app: IPAApp, message: String?) {
        let left = app.containers.first?.appending(path: "Library/XLauncher-crash.txt")
        let calls = left.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        guard message != nil || calls != nil else { return } // it just quit
        if let left { try? FileManager.default.removeItem(at: left) }
        let tweaks = LiveContainer.tweaks.all(for: app.id).map { "\($0.name) \($0.version)" + ($0.isOn ? "" : " (off)") }
        let now = Date()
        let text = ["\(app.name), \(now.formatted(date: .abbreviated, time: .standard))", "Tweaks: " + (tweaks.isEmpty ? "none" : tweaks.joined(separator: ", ")), message, calls]
            .compactMap { $0 }.joined(separator: "\n\n")
        let time = now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? text.write(to: folder.appending(path: "\(time) \(app.name.replacing("/", with: "-")).txt"), atomically: true, encoding: .utf8)
        for old in all().dropFirst(kept) { try? FileManager.default.removeItem(at: old) }
    }

    /// The newest first.
    static func all() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
