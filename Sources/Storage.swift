import Foundation

let documentsFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
/// What XLauncher shares with the code it adds to IPA apps. Not visible in the Files app.
let sharedFolder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appending(path: "XLauncher")

/// One JSON file in Documents.
struct JSONFile<Value: Codable> {
    private let url: URL

    init(_ name: String, folder: URL = documentsFolder) { url = folder.appending(path: name) }

    func load() -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
        } catch {
            // Keep the unreadable file, so the next save cannot overwrite it.
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unreadable-\(UUID().uuidString)"))
            return nil
        }
    }

    func save(_ value: Value) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

enum Plist {
    static func read(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    static func write(_ value: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0).write(to: url, options: .atomic)
    }
}
