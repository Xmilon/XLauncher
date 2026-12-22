import Foundation

/// An installed app: a folder in Documents/Applications, in LiveContainer's layout.
struct IPAApp: Identifiable, Equatable {
    /// Folder name, such as Game.app.
    let id: String
    let bundle: URL
    let name: String
    let version: String
    let bundleID: String
    let icon: URL?
    let executable: URL?
    /// Data folders, the app's own first.
    let containers: [URL]
    let needsJIT: Bool
    /// LiveContainer's own debugger script for this app, in base64.
    let jitScript: String?
    /// UISupportedInterfaceOrientations, such as UIInterfaceOrientationLandscapeLeft.
    let orientations: [String]
    /// From its Info.plist, so an app that hides the status bar only later still counts as showing it.
    let hidesStatusBar: Bool
    /// Known to want JIT, so it is on until the user turns it off.
    let suggestsJIT: Bool
    /// Listed under Developer on the Apps page, only while Developer is on. The example apps start there.
    let isDeveloper: Bool

    static func all(in documents: URL = documentsFolder) -> [IPAApp] {
        let bundles = (try? FileManager.default.contentsOfDirectory(at: documents.appending(path: "Applications"), includingPropertiesForKeys: nil)) ?? []
        return bundles.filter { $0.pathExtension == "app" }.compactMap { IPAApp(bundle: $0, documents: documents) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Nil for hidden and locked apps: LiveContainer asks for Face ID before opening those.
    init?(bundle: URL, documents: URL = documentsFolder) {
        guard let info = Plist.read(bundle.appending(path: "Info.plist")) else { return nil }
        let settings = Plist.read(bundle.appending(path: "LCAppInfo.plist")) ?? [:]
        if settings["isHidden"] as? Bool == true || settings["isLocked"] as? Bool == true { return nil }
        self.bundle = bundle
        id = bundle.lastPathComponent
        name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundle.deletingPathExtension().lastPathComponent
        version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String ?? "?"
        bundleID = info["CFBundleIdentifier"] as? String ?? "?"
        suggestsJIT = Self.suggestsJIT(info)
        needsJIT = settings["isJITNeeded"] as? Bool ?? suggestsJIT
        jitScript = (settings["jitLaunchScriptJs"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        isDeveloper = settings["isDeveloperApp"] as? Bool ?? bundleID.hasPrefix("com.xmilon.")
        orientations = info["UISupportedInterfaceOrientations~iphone"] as? [String] ?? info["UISupportedInterfaceOrientations"] as? [String] ?? []
        hidesStatusBar = info["UIStatusBarHidden"] as? Bool ?? false
        executable = (info["CFBundleExecutable"] as? String).map { bundle.appending(path: $0) }
        // The names come from a file an IPA app can change, so never leave the data folder.
        containers = (settings["LCContainers"] as? [[String: Any]] ?? []).compactMap { $0["folderName"] as? String }
            .filter { !$0.isEmpty && !$0.contains("/") && !$0.hasPrefix(".") }
            .map { documents.appending(path: "Data/Application").appending(path: $0) }
        let icons = (info["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let prefixes = icons?["CFBundleIconFiles"] as? [String] ?? info["CFBundleIconFiles"] as? [String]
            ?? (info["CFBundleIconFile"] as? String).map { [$0] } ?? []
        let files = (try? FileManager.default.contentsOfDirectory(at: bundle, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        icon = files.filter { file in file.pathExtension == "png" && prefixes.contains { file.lastPathComponent.hasPrefix($0) } }
            .max { Self.size($0) < Self.size($1) }
    }

    /// Emulators and virtual machines that are much faster with JIT, by bundle ID prefix. Other apps can ask with XLauncherNeedsJIT.
    static let jitApps = ["com.aoshuang.manicemu", "com.rileytestut.delta", "org.ppsspp.", "me.oatmealdome.dolphinios", "com.utmapp.utm",
                          "com.stossy11.melonx", "org.provenance-emu.", "com.libretro.", "com.flyinghead.flycast", "com.virtualapplications.play"]

    static func suggestsJIT(_ info: [String: Any]) -> Bool {
        let id = (info["CFBundleIdentifier"] as? String ?? "").lowercased()
        return info["XLauncherNeedsJIT"] as? Bool == true || jitApps.contains { id.hasPrefix($0) }
    }

    func set(_ key: String, _ value: Any) throws {
        let file = bundle.appending(path: "LCAppInfo.plist")
        var settings = Plist.read(file) ?? [:]
        settings[key] = value
        try Plist.write(settings, to: file)
    }

    /// Deletes the app and its data.
    func delete(sharedFolder: URL = sharedFolder) throws {
        try FileManager.default.removeItem(at: bundle)
        for data in containers where FileManager.default.fileExists(atPath: data.path) { try FileManager.default.removeItem(at: data) }
        try? FileManager.default.removeItem(at: AppPermissions.file(for: id, in: sharedFolder))
    }

    private static func size(_ file: URL) -> Int { (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}

/// Answers to the questions in Guest/Permissions.m.
enum AppPermissions {
    static let all = [("microphone", "Microphone", "mic.fill"), ("camera", "Camera", "camera.fill"), ("location", "Location", "location.fill"),
                      ("photos", "Photos", "photo.fill"), ("contacts", "Contacts", "person.2.fill"), ("calendar", "Calendar", "calendar"),
                      ("reminders", "Reminders", "checklist"), ("notifications", "Notifications", "bell.fill")]

    static func file(for app: String, in folder: URL = sharedFolder) -> URL { folder.appending(path: "Permissions/\(app).plist") }

    static func read(_ app: String, in folder: URL = sharedFolder) -> [String: Bool] {
        (Plist.read(file(for: app, in: folder)) ?? [:]).compactMapValues { $0 as? Bool }
    }

    /// Nil makes the app ask again.
    static func set(_ permission: String, _ allowed: Bool?, for app: String, in folder: URL = sharedFolder) throws {
        var answers = read(app, in: folder)
        answers[permission] = allowed
        let file = file(for: app, in: folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Plist.write(answers, to: file)
    }
}
