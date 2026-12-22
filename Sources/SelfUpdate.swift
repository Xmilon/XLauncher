import Foundation

/// Installs a new XLauncher over this one on the iPhone itself: signed here with the imported certificate,
/// installed through the loopback VPN that JIT uses. Apps and their data stay, as with an install from the PC.
enum SelfUpdate {
    struct Failure: LocalizedError { let errorDescription: String? }

    /// Gives a new build this installation's bundle IDs and profiles, which the PC tool chose when it installed it.
    /// Renewal passes fresh profiles instead, by part ("." for the app, "PlugIns/X.appex" for an extension).
    static func adopt(_ app: URL, profiles: [String: Data]? = nil) throws {
        let installed = Bundle.main.bundleURL
        for part in ["."] + ((try? FileManager.default.contentsOfDirectory(atPath: installed.appending(path: "PlugIns").path)) ?? []).map({ "PlugIns/\($0)" }) {
            let from = installed.appending(path: part), to = app.appending(path: part)
            guard FileManager.default.fileExists(atPath: to.path) else { continue }
            let profile = to.appending(path: "embedded.mobileprovision")
            try? FileManager.default.removeItem(at: profile)
            if let profiles {
                guard let fresh = profiles[part] else { throw Failure(errorDescription: "No new profile for \(part).") }
                try fresh.write(to: profile)
            } else {
                try FileManager.default.copyItem(at: from.appending(path: "embedded.mobileprovision"), to: profile)
            }
            let infoFile = to.appending(path: "Info.plist")
            guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoFile), format: nil) as? [String: Any],
                  let id = Bundle(url: from)?.bundleIdentifier else { throw Failure(errorDescription: "\(part) has no Info.plist.") }
            info["CFBundleIdentifier"] = id
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: infoFile)
        }
    }

    /// Signs and installs an unpacked XLauncher.app. iOS closes XLauncher near the end, so this only returns on failure.
    static func install(_ app: URL, profiles: [String: Data]? = nil, progress: @escaping @Sendable (String) -> Void) async throws {
        guard FileManager.default.fileExists(atPath: JIT.pairingFile.path) else { throw Failure(errorDescription: "Import a pairing file first, as for JIT.") }
        try await Task.detached {
            progress("Preparing")
            try adopt(app, profiles: profiles)
            progress("Signing")
            if let error = XLSignForInstall(app.path) { throw Failure(errorDescription: "Could not sign: \(error)") }
            guard let library = dlopen(Bundle.main.bundleURL.appending(path: "Frameworks/XLDebugger.dylib").path, RTLD_NOW),
                  let symbol = dlsym(library, "XLInstallApp") else { throw Failure(errorDescription: "The installer is missing.") }
            typealias Install = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, @convention(c) (UnsafePointer<CChar>) -> Void) -> UnsafeMutablePointer<CChar>?
            SelfUpdate.report = progress
            let error = unsafeBitCast(symbol, to: Install.self)(app.path, JIT.pairingFile.path) { SelfUpdate.report?(String(cString: $0)) }
            if let error { defer { free(error) }; throw Failure(errorDescription: String(cString: error)) }
        }.value
    }

    /// For the C callback above, which cannot capture.
    nonisolated(unsafe) private static var report: (@Sendable (String) -> Void)?

    /// Installs a copy of the running XLauncher: with fresh profiles to renew it, or without, from Developer tools,
    /// to test the whole path without a new version.
    static func reinstallThisVersion(profiles: [String: Data]? = nil, progress: @escaping @Sendable (String) -> Void) async throws {
        let copy = URL.temporaryDirectory.appending(path: "Reinstall/XLauncher.app")
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: copy)
        try await install(copy, profiles: profiles, progress: progress)
    }
}
