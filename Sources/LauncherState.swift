import Foundation

struct LogEntry: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case installed, uninstalled, renewed, icons, backup, restored, updated }

    var id = UUID()
    var date = Date()
    let kind: Kind
    let text: String
}

struct LauncherState: Codable, Equatable {
    var log: [LogEntry] = []
    var signed: Date?
    /// Names of the installed apps by folder name. Optional, so state saved before this existed still loads.
    var ipas: [String: String]?
    /// Folder names, last opened first.
    var recent: [String]?
    /// Folder names chosen for Home Screen icons. nil = every app.
    var iconApps: [String]?

    /// Newest first. Keeps the last 500 entries.
    mutating func record(_ kind: LogEntry.Kind, _ text: String) {
        log.insert(LogEntry(kind: kind, text: text), at: 0)
        log = Array(log.prefix(500))
    }

    /// Logs apps that were added or removed since last time, here or in LiveContainer's interface.
    mutating func noteApps(_ current: [String: String]) {
        let known = ipas ?? [:]
        for (id, name) in current.sorted(by: { $0.value < $1.value }) where known[id] == nil { record(.installed, "Installed \(name)") }
        for (id, name) in known.sorted(by: { $0.value < $1.value }) where current[id] == nil { record(.uninstalled, "Uninstalled \(name)") }
        ipas = current
    }

    mutating func noteOpened(_ id: String) {
        recent = [id] + (recent ?? []).filter { $0 != id }
    }

    mutating func noteSigning(_ date: Date?) {
        guard let date, date != signed else { return }
        signed = date
        record(.renewed, "XLauncher renewed")
    }
}
