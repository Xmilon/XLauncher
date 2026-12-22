import Foundation

enum AppBackup {
    static func zip(_ folder: URL, to target: URL) throws {
        var coordinationError: NSError?, copyError: Error?
        // Reading "for uploading" makes the system zip a folder.
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zip in
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: zip, to: target)
            } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
    }

    /// Swaps in the backup once it is fully unpacked, and puts the old data back if that fails.
    static func restore(_ zip: URL, to folder: URL, unpack: @Sendable (URL, URL) async throws -> Void) async throws {
        let fm = FileManager.default, info = "LCContainerInfo.plist"
        let staging = fm.temporaryDirectory.appending(path: "Restore-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let unpacked = staging.appending(path: "unpacked")
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try await unpack(zip, unpacked)
        guard let data = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { fm.fileExists(atPath: $0.appending(path: info).path) }) else { throw InstallError("This is not a backup made by XLauncher.") }
        // This belongs to the installed app, not to the backup.
        try fm.removeItem(at: data.appending(path: info))
        try fm.copyItem(at: folder.appending(path: info), to: data.appending(path: info))
        let old = staging.appending(path: "old")
        try fm.moveItem(at: folder, to: old)
        do { try fm.moveItem(at: data, to: folder) } catch { try fm.moveItem(at: old, to: folder); throw error }
    }
}
