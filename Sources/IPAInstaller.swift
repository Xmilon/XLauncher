import Foundation

struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Installs an .ipa in LiveContainer's layout. An app with the same bundle ID is updated and keeps its data and settings.
struct IPAInstaller: Sendable {
    var documents = documentsFolder
    let unpack: @Sendable (_ ipa: URL, _ folder: URL) async throws -> Void
    let sign: @Sendable (_ bundle: URL, _ isNew: Bool) async throws -> Void

    /// Returns the app's folder name.
    func install(_ ipa: URL) async throws -> String {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "Install-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try await unpack(ipa, staging)

        let payload = (try? fm.contentsOfDirectory(at: staging.appending(path: "Payload"), includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        guard let bundle = payload.first(where: { $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }),
              let info = Plist.read(bundle.appending(path: "Info.plist")) else { throw InstallError("This is not an iOS app (.ipa) file.") }
        guard let bundleID = info["CFBundleIdentifier"] as? String, Self.isSafe(bundleID),
              let executable = info["CFBundleExecutable"] as? String, !executable.contains("/"),
              fm.fileExists(atPath: bundle.appending(path: executable).path) else { throw InstallError("This app is damaged or incomplete.") }

        let id = bundleID + ".app"
        let target = documents.appending(path: "Applications").appending(path: id)
        let previous = Plist.read(target.appending(path: "LCAppInfo.plist"))
        var settings = Self.settings(from: previous)
        if settings["LCDataUUID"] == nil {
            let data = UUID().uuidString
            settings["LCDataUUID"] = data
            settings["LCContainers"] = [["folderName": data, "name": data]]
            try createContainer(data, bundleID: bundleID)
        }
        settings["installationDate"] = Date()
        try Plist.write(settings, to: bundle.appending(path: "LCAppInfo.plist"))
        try await sign(bundle, previous == nil)

        // Only replace the old version once the new one is ready.
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = staging.appending(path: "old")
        if fm.fileExists(atPath: target.path) { try fm.moveItem(at: target, to: old) }
        do { try fm.moveItem(at: bundle, to: target) } catch {
            if fm.fileExists(atPath: old.path) { try fm.moveItem(at: old, to: target) }
            throw error
        }
        return id
    }

    /// Becomes a folder name.
    static func isSafe(_ bundleID: String) -> Bool {
        !bundleID.isEmpty && !bundleID.hasPrefix(".") && bundleID.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
        }
    }

    /// Everything the user chose, without what LiveContainer worked out about the old executable.
    static func settings(from previous: [String: Any]?) -> [String: Any] {
        let derived: Set = ["LCPatchRevision", "segCountMismatch", "LCTweakLoaderCantInject", "dontInjectTweakLoader", "is32bit",
                            "cachedColor", "cachedColorDark", "LCClassicModeCache"]
        return (previous ?? [:]).filter { !derived.contains($0.key) }
    }

    private func createContainer(_ name: String, bundleID: String) throws {
        let folder = documents.appending(path: "Data/Application").appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // LiveContainer gives each app one of 128 keychain groups.
        try Plist.write(["appIdentifier": bundleID, "name": name, "keychainGroupId": Int.random(in: 0..<128),
                         "isolateAppGroup": false, "spoofIdentifierForVendor": false], to: folder.appending(path: "LCContainerInfo.plist"))
    }
}
