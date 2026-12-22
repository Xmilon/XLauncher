import Foundation

/// Settings > Developer: extra screens and the stats box over apps. Off for normal users.
/// Apps in the switcher's helper process cannot read XLauncher's folder, so each app's data folder gets
/// Library/XLauncher-developer.plist while this is on (read by Guest/Developer.m and Guest/Memory.m).
enum Developer {
    private static let marker = sharedFolder.appending(path: "developer")
    /// The old name from when the box was only for JIT apps, kept so the choice survives.
    private static let statsMarker = sharedFolder.appending(path: "jit-stats")

    static var isOn: Bool {
        get { FileManager.default.fileExists(atPath: marker.path) }
        set { setMarker(marker, newValue) }
    }

    static var showsStats: Bool {
        get { FileManager.default.fileExists(atPath: statsMarker.path) }
        set { setMarker(statsMarker, newValue) }
    }

    /// Writes or removes every app's copy of the settings.
    static func sync(_ apps: [IPAApp]) {
        for folder in apps.flatMap(\.containers) { write(isOn ? ["stats": showsStats] : nil, in: folder) }
    }

    /// The app crashes itself a few seconds after it next opens.
    static func crashOnce(_ app: IPAApp) {
        for folder in app.containers { write(["stats": showsStats, "crash": true], in: folder) }
    }

    /// What the app writes to stdout and stderr, since it last opened with Developer on.
    static func output(of app: IPAApp) -> URL? {
        app.containers.first.map { $0.appending(path: "Library/XLauncher-output.log") }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// What an app in the switcher reports every 2 seconds (Guest/Memory.m): memory in MB, and processor use in percent of one core.
    /// Nil when it stopped, such as one iOS has paused.
    static func usage(of app: IPAApp) -> (memory: Int, processor: Double)? {
        guard let file = app.containers.first?.appending(path: "Library/XLauncher-memory.txt"),
              let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date, written.timeIntervalSinceNow > -6,
              let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count == 2, let memory = Int(parts[0]), let processor = Double(parts[1]) else { return nil }
        return (memory, processor)
    }

    private static func write(_ settings: [String: Any]?, in folder: URL) {
        let file = folder.appending(path: "Library/XLauncher-developer.plist")
        if let settings { try? Plist.write(settings, to: file) } else { try? FileManager.default.removeItem(at: file) }
    }

    private static func setMarker(_ url: URL, _ on: Bool) {
        if on { FileManager.default.createFile(atPath: url.path, contents: nil) } else { try? FileManager.default.removeItem(at: url) }
    }
}
