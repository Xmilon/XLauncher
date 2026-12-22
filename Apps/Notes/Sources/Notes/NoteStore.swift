import Foundation

struct NoteStore {
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(path: "notes.json")

    func load() -> [Note] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        do { return try JSONDecoder().decode([Note].self, from: Data(contentsOf: file)) } catch {
            // Keep the unreadable file, so the next save cannot overwrite it.
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(UUID().uuidString)"))
            return []
        }
    }

    func save(_ notes: [Note]) throws {
        try JSONEncoder().encode(notes).write(to: file, options: .atomic)
        // XLauncher's widget shows the first note. Only set when XLauncher opened this app.
        guard let widget = ProcessInfo.processInfo.environment["XLAUNCHER_WIDGET"] else { return }
        let first = notes.first { !$0.isBlank }
        try? JSONEncoder().encode(["title": first?.title ?? "Notes", "text": first?.preview ?? "No notes"]).write(to: URL(filePath: widget), options: .atomic)
    }
}
