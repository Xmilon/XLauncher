import CryptoKit
import Network
import SwiftUI
import WidgetKit

struct IconProfile: Identifiable {
    let id = UUID()
    let url: URL
}

struct JITProblem: Identifiable {
    let id = UUID()
    let app: IPAApp
    let reason: String
}

@MainActor @Observable final class Launcher {
    private(set) var state: LauncherState
    private(set) var apps: [IPAApp] = []
    /// What is happening right now, shown over the screen.
    private(set) var busy: String?
    private(set) var hasCertificate = XLHasCertificate()
    private(set) var debugMode = DebugMode.isOn
    var developer = Developer.isOn {
        didSet {
            Developer.isOn = developer
            Developer.sync(apps)
        }
    }
    var message: String?
    var offerIcons = false
    /// The profile is in the Settings app and waits for its owner.
    var iconsWait = false
    private(set) var preparesIcons = false
    var iconProfile: IconProfile?
    var importsCertificate = false
    var jitProblem: JITProblem?
    /// Waits for a yes before closing the apps kept open.
    var closesOthers: IPAApp?
    let signing = SigningInfo.current()
    private var widgetData: WidgetData?
    private var widgetListener: NWListener?
    private var widgetIcons: [String: Data] = [:]
    private let server = ProfileServer()
    private let file = JSONFile<LauncherState>("launcher.json")

    init() {
        state = file.load() ?? LauncherState()
        attempt("Could not create XLauncher's folder") { try FileManager.default.createDirectory(at: sharedFolder, withIntermediateDirectories: true) }
        let signed = signing?.signed
        update { $0.noteSigning(signed) }
        if let error = LiveContainer.takeError() { message = "The last app did not start: \(error)" }
        if let version = Updater.takeFinishedUpdate() { update { $0.record(.updated, "Updated XLauncher to \(version)") } }
        Updater.shared.start()
    }

    /// Called whenever XLauncher comes to the front.
    func activate() async {
        refresh()
        Renewal.shared.importFromPC()
        if busy == nil { Task { await Renewal.shared.renewIfDue() } }
        // Left over from a JIT app that ended before it could turn Mobile Data on again.
        if let made = try? JIT.mobileDataOff.resourceValues(forKeys: [.creationDateKey]).creationDate, made < .now - 60 { JIT.turnOnMobileData() }
        await installBundledApps()
        let dropped = DebugMode.droppedApps()
        guard busy == nil, hasCertificate, !dropped.isEmpty else { return }
        let opens = DebugMode.takeOpenRequest()
        for ipa in dropped {
            let id = await install(ipa)
            try? FileManager.default.removeItem(at: ipa)
            if ipa.lastPathComponent == opens, let app = apps.first(where: { $0.id == id }) { open(app) }
        }
    }

    /// Our own apps ship inside XLauncher (./build.sh --test-apps) and land in the Developer section.
    /// A changed one is installed again after an update; one the user deleted stays deleted until it changes.
    private func installBundledApps() async {
        guard busy == nil, hasCertificate else { return }
        let folder = Bundle.main.bundleURL.appending(path: "TestApps")
        for ipa in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where ipa.pathExtension == "ipa" {
            guard let data = try? Data(contentsOf: ipa, options: .mappedIfSafe) else { continue }
            let stamp = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), key = "bundled." + ipa.lastPathComponent
            let known = UserDefaults.standard.string(forKey: key)
            guard known != stamp else { continue }
            UserDefaults.standard.set(stamp, forKey: key)
            // Already here from before XLauncher shipped it: keep that copy until the next change.
            if known == nil, apps.contains(where: { $0.name == ipa.deletingPathExtension().lastPathComponent }) { continue }
            await install(ipa)
        }
    }

    private func refresh() {
        apps = IPAApp.all()
        hasCertificate = XLHasCertificate()
        Switcher.shareSwipeChoice()
        let names = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0.name) })
        if names != state.ipas { update { $0.noteApps(names) } }
        if Developer.isOn { Developer.sync(apps) } // new apps get the settings too
        writeWidgetData()
    }

    private func update(_ change: (inout LauncherState) -> Void) {
        // Change a copy: Swift aborts if the closure reads state while state itself is being changed.
        var changed = state
        change(&changed)
        state = changed
        attempt("Could not save XLauncher's data") { try file.save(state) }
    }

    @discardableResult
    private func attempt(_ failure: String, _ work: () throws -> Void) -> Bool {
        do { try work(); return true } catch {
            message = "\(failure): \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Opening

    func open(_ app: IPAApp, withJIT: Bool = true) {
        guard busy == nil else { return }
        guard hasCertificate else { importsCertificate = true; return }
        // Opening the old way takes over XLauncher's process, and the open apps go with it.
        if !Switcher.isOn, !Switcher.shared.openIDs.isEmpty, !Switcher.shared.openIDs.contains(app.id), closesOthers?.id != app.id { closesOthers = app; return }
        closesOthers = nil
        let inSwitcher = Switcher.isOn
        if Switcher.shared.openIDs.contains(app.id) { // it runs already, with JIT if it uses it
            update { $0.noteOpened(app.id) }
            writeWidgetData()
            Switcher.shared.open(app)
            return
        }
        if app.needsJIT, withJIT, JIT.turnOffMobileData(then: AppLink.url(opening: app.id)) { return }
        busy = "Opening \(app.name)"
        Task {
            defer { busy = nil }
            do {
                if app.executable.map(LiveContainer.isSigned) != true {
                    busy = "Signing \(app.name)"
                    try await LiveContainer.sign(app.bundle, isNew: false)
                }
                if app.needsJIT {
                    // A suggested app has no setting yet, and the app's own code reads it (Guest/JIT.m).
                    try app.set("isJITNeeded", true)
                    if withJIT {
                        do { try await JIT.prepare { text in Task { @MainActor in self.busy = text } } } catch {
                            JIT.turnOnMobileData()
                            jitProblem = JITProblem(app: app, reason: error.localizedDescription)
                            return
                        }
                    }
                }
                update { $0.noteOpened(app.id) }
                writeWidgetData()
                if inSwitcher {
                    try await Switcher.shared.prepare()
                    Switcher.shared.onError = { self.message = $0 }
                    Switcher.shared.open(app, withJIT: app.needsJIT && withJIT)
                } else {
                    if app.needsJIT, !withJIT { try JIT.skipOnce() }
                    await Switcher.shared.closeAll()
                    if !LiveContainer.launch(app.id) { message = "Could not start \(app.name)." }
                }
            } catch { message = error.localizedDescription }
        }
    }

    func open(_ url: URL) {
        if url.isFileURL { Task { await install(url) }; return }
        JIT.noteShortcutResult(url)
        guard let id = AppLink.app(in: url), id != "ui" else { return }
        // Only apps shown here: hidden and locked ones must go through LiveContainer's Face ID check.
        // A tap that starts XLauncher comes before the first refresh.
        if let app = apps.first(where: { $0.id == id }) ?? IPAApp.all().first(where: { $0.id == id }) { open(app) } else { message = "That app is not installed." }
    }

    /// Starts XLauncher's process again, like LiveContainer does to open an app.
    func restart() {
        Task {
            await Switcher.shared.closeAll()
            if !LiveContainer.launch("ui") { message = "Could not restart XLauncher." }
        }
    }

    func showLiveContainer() {
        Task {
            await Switcher.shared.closeAll()
            if !LiveContainer.showInterface() { message = "Could not open LiveContainer." }
        }
    }

    // MARK: Installing

    @discardableResult
    func install(_ ipa: URL) async -> String? {
        guard hasCertificate else { importsCertificate = true; return nil }
        busy = "Installing \(ipa.deletingPathExtension().lastPathComponent)"
        defer { busy = nil }
        let scoped = ipa.startAccessingSecurityScopedResource()
        defer { if scoped { ipa.stopAccessingSecurityScopedResource() } }
        do {
            let known = Set(apps.map(\.id))
            let id = try await LiveContainer.installer.install(ipa)
            refresh()
            if !known.contains(id) { offerIcons = true }
            return id
        } catch { message = error.localizedDescription; return nil }
    }

    func uninstall(_ app: IPAApp) {
        guard attempt("Could not delete \(app.name)", { try app.delete() }) else { return }
        refresh()
        offerIcons = true
    }

    func setJIT(_ on: Bool, for app: IPAApp) {
        attempt("Could not change this setting") { try app.set("isJITNeeded", on) }
        refresh()
    }

    func setDeveloper(_ on: Bool, for app: IPAApp) {
        attempt("Could not change this setting") { try app.set("isDeveloperApp", on) }
        refresh()
    }

    func setPermission(_ permission: String, _ allowed: Bool?, for app: IPAApp) {
        attempt("Could not change this permission") { try AppPermissions.set(permission, allowed, for: app.id) }
    }

    /// Returns whether it worked.
    func importCertificate(_ file: URL, password: String) -> Bool {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard attempt("Could not import the certificate", {
            if let problem = XLImportCertificate(try Data(contentsOf: file), password) { throw InstallError(problem) }
        }) else { return false }
        hasCertificate = true
        return true
    }

    // MARK: App data

    /// A zip of the app's data folder.
    func makeBackup(of app: IPAApp) async -> URL? {
        guard let folder = app.containers.first else { message = "\(app.name) has no data yet."; return nil }
        busy = "Backing up \(app.name)"
        defer { busy = nil }
        let target = FileManager.default.temporaryDirectory.appending(path: "\(app.name) data.zip")
        do {
            try await Task.detached { try AppBackup.zip(folder, to: target) }.value
            return target
        } catch { message = "Could not create the backup: \(error.localizedDescription)"; return nil }
    }

    func backupSaved(_ app: IPAApp, _ result: Result<URL, Error>) {
        switch result {
        case .success: update { $0.record(.backup, "Backed up \(app.name)") }
        case .failure(let error): message = "Could not save the backup: \(error.localizedDescription)"
        }
    }

    func restore(_ app: IPAApp, from zip: URL) async {
        guard let folder = app.containers.first else { message = "\(app.name) has no data folder."; return }
        busy = "Restoring \(app.name)"
        defer { busy = nil }
        let scoped = zip.startAccessingSecurityScopedResource()
        defer { if scoped { zip.stopAccessingSecurityScopedResource() } }
        do {
            try await AppBackup.restore(zip, to: folder) { try await LiveContainer.unpack($0, to: $1) }
            update { $0.record(.restored, "Restored \(app.name)") }
        } catch { message = "Could not restore the backup: \(error.localizedDescription)" }
    }

    // MARK: Home Screen and widget

    /// Apps chosen for Home Screen icons; every app until the user picks a subset.
    func chosenIconApps() -> [IPAApp] {
        guard let ids = state.iconApps else { return apps }
        return apps.filter { ids.contains($0.id) }
    }

    func isIconChosen(_ app: IPAApp) -> Bool { state.iconApps?.contains(app.id) ?? true }

    func toggleIcon(_ app: IPAApp) {
        var ids = Set(state.iconApps ?? apps.map(\.id))
        if ids.contains(app.id) { ids.remove(app.id) } else { ids.insert(app.id) }
        update { $0.iconApps = apps.map(\.id).filter(ids.contains) }
    }

    func updateHomeScreen() async {
        let chosen = chosenIconApps()
        guard !chosen.isEmpty else {
            message = "No apps installed. To remove the icons, delete the XLauncher icons profile in Settings > General > VPN & Device Management."
            return
        }
        do {
            let icons = chosen.map { HomeScreenProfile.Icon(id: $0.id, name: $0.name, url: AppLink.url(opening: $0.id), png: Self.png($0) ?? Data()) }
            let profile = try HomeScreenProfile.make(icons: icons, bundleID: Bundle.main.bundleIdentifier ?? "xlauncher")
            preparesIcons = true
            defer { preparesIcons = false }
            // Straight to the Settings app when XLauncher can reach iOS as a computer does; else through a web page, the only way for an app.
            if JIT.isPaired, (try? await PhoneControl.install(profile: profile)) != nil {
                iconsWait = true
                if (try? await PhoneControl.shared.approve(profile: HomeScreenProfile.name)) != nil { offerIcons = false }
            } else { iconProfile = IconProfile(url: try await server.serve(profile)) }
            let names = chosen.map(\.name).joined(separator: ", ")
            update { $0.record(.icons, "Home Screen icons prepared: \(names)") }
        } catch { message = "Could not create the icons: \(error.localizedDescription)" }
    }

    func iconProfileClosed() {
        server.stop()
        iconsWait = true
    }

    func openProfileSettings() { UIApplication.shared.open(URL(string: "App-prefs:")!) }

    private static func png(_ app: IPAApp, scale: CGFloat = 3) -> Data? {
        let renderer = ImageRenderer(content: AppIcon(app: app, size: 60))
        renderer.scale = scale
        renderer.isOpaque = true // web clips with an alpha channel show up black on the Home Screen
        return renderer.uiImage?.pngData()
    }

    func writeWidgetData() {
        let recent = state.recent ?? []
        let ordered = recent.compactMap { id in apps.first { $0.id == id } } + apps.filter { !recent.contains($0.id) }
        let theme = (UserDefaults.standard.string(forKey: "theme").flatMap(ThemeColor.init(rawValue:)) ?? .standard).rawValue
        let data = WidgetData(expires: signing?.expires, theme: theme, apps: ordered.map { app in
            let key = "\(app.id) \(app.version)"
            if widgetIcons[key] == nil { widgetIcons[key] = Self.png(app, scale: 2) }
            return .init(id: app.id, name: app.name, link: AppLink.url(opening: app.id), icon: widgetIcons[key], news: WidgetData.news(in: app.containers))
        })
        guard data != widgetData else { return }
        widgetData = data
        widgetListener?.cancel()
        widgetListener = (try? JSONEncoder().encode(data)).flatMap(WidgetChannel.serve)
        WidgetCenter.shared.reloadAllTimelines()
    }

    func setDebugMode(_ on: Bool) {
        attempt("Could not change debug mode") { try DebugMode.set(on) }
        debugMode = DebugMode.isOn
    }
}
