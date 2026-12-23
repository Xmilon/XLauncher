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

    /// What iosxinject (tools/inject) asks for: a tweak to install, remove, or turn on or off.
    struct TweakRequest: Decodable {
        let id: String
        let action: String
        let app: String
        /// A .deb in dropFolder, to install.
        let file: String?
        /// Its package name, for the rest.
        let tweak: String?
    }
    struct TweakAnswer: Encodable {
        let id: String
        var error: String?
        var warnings: [String] = []
        var log: [String] = []
    }

    static func takeTweakRequest() -> TweakRequest? {
        let file = dropFolder.appending(path: "tweak-request.json")
        guard isOn, let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.removeItem(at: file)
        return try? JSONDecoder().decode(TweakRequest.self, from: data)
    }

    static func answer(_ answer: TweakAnswer) {
        try? JSONEncoder().encode(answer).write(to: dropFolder.appending(path: "tweak-answer.json"), options: .atomic)
    }

    /// The file name of a dropped app to open once it is installed, as the VS Code extension asks (tools/control device install).
    static func takeOpenRequest() -> String? {
        let file = dropFolder.appending(path: "open")
        defer { try? FileManager.default.removeItem(at: file) }
        return try? String(contentsOf: file, encoding: .utf8)
    }
}
