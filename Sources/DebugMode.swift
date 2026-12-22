import Foundation

/// Lets tools/phone work with this iPhone over USB. The tool checks this switch before everything it does.
enum DebugMode {
    private static let marker = sharedFolder.appending(path: "debug")
    static let dropFolder = documentsFolder.appending(path: "Debug")

    static var isOn: Bool { FileManager.default.fileExists(atPath: marker.path) }

    static func set(_ on: Bool) throws {
        if on { try Data().write(to: marker) } else if isOn { try FileManager.default.removeItem(at: marker) }
    }

    /// Apps copied here over USB, waiting to be installed.
    static func droppedApps() -> [URL] {
        guard isOn else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: dropFolder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "ipa" }
    }

    /// The file name of a dropped app to open once it is installed, as the VS Code extension asks (tools/control device install).
    static func takeOpenRequest() -> String? {
        let file = dropFolder.appending(path: "open")
        defer { try? FileManager.default.removeItem(at: file) }
        return try? String(contentsOf: file, encoding: .utf8)
    }
}
