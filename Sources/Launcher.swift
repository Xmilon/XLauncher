import CryptoKit
import Network
import SwiftUI
import WidgetKit

struct JITProblem: Identifiable {
    let id = UUID()
    let app: IPAApp
    let reason: String
}

@MainActor @Observable final class Launcher {
    static let shared = Launcher()

    private(set) var state: LauncherState
    private(set) var apps: [IPAApp] = []
    /// What is happening right now, shown over the screen.
    private(set) var busy: String?
    /// Its Home Screen icon was tapped: shown instead of XLauncher's own page until it runs.
    var openingFromIcon: IPAApp?
    private(set) var hasCertificate = XLHasCertificate()
    /// Apps running now, kept in step by Switcher.
    var openIDs: Set<String> = []
    private(set) var debugMode = DebugMode.isOn
    var developer = Developer.isOn {
        didSet {
            Developer.isOn = developer
            Developer.sync(apps)
        }
    }
    var message: String?
    var offerIcons = false
    var importsCertificate = false
    var jitProblem: JITProblem?
    /// Got no iOS card because the VPN is off: asks what to do.
    var needsVPN: IPAApp?
    /// Waits for a yes before closing the apps kept open.
    var closesOthers: IPAApp?
    let signing = SigningInfo.current()
    private var updatesApps = false
    /// Tapped while an app was being updated.
    private var opensNext: IPAApp?
    private var shortcutNames: [String: String] = [:]
    private var widgetData: WidgetData?
    private var widgetListener: NWListener?
    private var widgetIcons: [String: Data] = [:]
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
        certificateFromPC()
        if busy == nil { Task { await Renewal.shared.renewIfDue() } }
        // Left over from a JIT app that ended before it could turn Mobile Data on again.
        if let made = try? JIT.mobileDataOff.resourceValues(forKeys: [.creationDateKey]).creationDate, made < .now - 60 { JIT.turnOnMobileData() }
        await installBundledApps()
        await updateApps()
        if busy == nil, let request = DebugMode.takeTweakRequest() { await handle(request) }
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

    /// Installs newer versions of installed apps from the folder picked in Settings. New apps there are left to the user.
    func updateApps() async {
        guard busy == nil, !updatesApps, hasCertificate,
              let folder = AppUpdates.folder(UserDefaults.standard.data(forKey: AppUpdates.folderKey)) else { return }
        updatesApps = true
        let scoped = folder.startAccessingSecurityScopedResource()
        defer {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            updatesApps = false
            if let app = opensNext { opensNext = nil; open(app) }
        }
        for file in await Self.packages(in: folder) {
            guard let app = apps.first(where: { $0.bundleID == file.bundleID }), !Switcher.shared.openIDs.contains(app.id) else { continue }
            let old = Plist.read(app.bundle.appending(path: "Info.plist")) ?? [:]
            let installed = Plist.read(app.bundle.appending(path: "LCAppInfo.plist"))?["installationDate"] as? Date
            let new = ["CFBundleShortVersionString": file.version, "CFBundleVersion": file.build]
            let stamp = "\(file.url.lastPathComponent) \(file.added.timeIntervalSince1970)"
            let failed = UserDefaults.standard.stringArray(forKey: AppUpdates.failedKey) ?? []
            guard AppUpdates.isUpdate(new, added: file.added, over: old, installed: installed), !failed.contains(stamp) else { continue }
            guard busy == nil else { return } // an app is opening; the next time XLauncher comes to the front
            if await install(file.url) == nil { UserDefaults.standard.set(failed + [stamp], forKey: AppUpdates.failedKey) } else {
                update { $0.record(.updated, "Updated \(app.name) to \(file.version)") }
            }
        }
    }

    private struct Package: Sendable { let url: URL, bundleID: String, version: String, build: String, added: Date }

    /// The .ipa files in a folder, last added first.
    nonisolated private static func packages(in folder: URL) async -> [Package] {
        await Task.detached {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .addedToDirectoryDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
            return files.filter { $0.pathExtension.lowercased() == "ipa" }.compactMap { file -> Package? in
                guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
                if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current { // still in iCloud: next time
                    try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                    return nil
                }
                guard let info = AppUpdates.info(of: file, inflate: { try ($0 as NSData).decompressed(using: .zlib) as Data }),
                      let id = info["CFBundleIdentifier"] as? String else { return nil }
                let added = max(values.contentModificationDate ?? .distantPast, values.addedToDirectoryDate ?? .distantPast)
                return Package(url: file, bundleID: id, version: info["CFBundleShortVersionString"] as? String ?? "",
                               build: info["CFBundleVersion"] as? String ?? "", added: added)
            }
            .sorted { $0.added > $1.added }
        }.value
    }

    private func refresh() {
        apps = IPAApp.all()
        hasCertificate = XLHasCertificate()
        Switcher.shareSwipeChoice()
        let names = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0.name) })
        if names != state.ipas { update { $0.noteApps(names) } }
        if names != shortcutNames { shortcutNames = names; Self.updateHomeIcons() }
        if Developer.isOn { Developer.sync(apps) } // new apps get the settings too
        writeWidgetData()
    }

    /// iOS forgets the apps at every install, and then the Home Screen icons do nothing. It asks for them again a few
    /// seconds after this call, so stay awake for it. Also called at every start: an icon starts XLauncher without a window, so without refresh().
    static func updateHomeIcons() {
        let application = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { application.endBackgroundTask(task) }
        task = application.beginBackgroundTask(expirationHandler: end)
        HomeIcons.updateAppShortcutParameters()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: end)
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

    /// With a card: into that iOS card, which is on the screen already.
    func open(_ app: IPAApp, withJIT: Bool = true, in card: Switcher? = nil) {
        guard busy == nil else {
            if updatesApps, card == nil { opensNext = app }
            if let card {
                card.note(busy ?? "")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if card.openHere.isEmpty { card.note(""); self.open(app, withJIT: withJIT, in: card) } }
            }
            return
        }
        guard hasCertificate else { importsCertificate = true; return }
        // Opening the old way takes over XLauncher's process, and the open apps go with it.
        if !Switcher.isOn, !Switcher.shared.openIDs.isEmpty, !Switcher.shared.openIDs.contains(app.id), closesOthers?.id != app.id { closesOthers = app; return }
        closesOthers = nil
        let inSwitcher = Switcher.isOn
        if let holder = Switcher.holding(app.id) { // it runs already, with JIT if it uses it
            update { $0.noteOpened(app.id) }
            writeWidgetData()
            if holder === Switcher.shared { holder.open(app) } else {
                Task { if await !Cards.open(app) { message = "\(app.name) is open in its own card, in the app switcher." } }
            }
            return
        }
        busy = "Opening \(app.name)"
        Task {
            defer { busy = nil }
            if app.needsJIT, withJIT {
                await JIT.turnOffMobileDataQuietly()
                if JIT.turnOffMobileData(then: AppLink.url(opening: app.id)) { return }
            }
            do {
                if app.executable.map(LiveContainer.isSigned) != true {
                    busy = "Signing \(app.name)"
                    try await LiveContainer.sign(app.bundle, isNew: false)
                }
                try LiveContainer.tweaks.repair(app.id, isSigned: LiveContainer.isSigned)
                if app.needsJIT {
                    // A suggested app has no setting yet, and the app's own code reads it (Guest/JIT.m).
                    try app.set("isJITNeeded", true)
                    if withJIT {
                        do { try await JIT.prepare { text in Task { @MainActor in self.busy = text } } } catch {
                            JIT.turnOnMobileData()
                            if let card { card.note("Could not turn on JIT. \(error.localizedDescription)\n\nTap to try again.") } else { jitProblem = JITProblem(app: app, reason: error.localizedDescription) }
                            return
                        }
                    }
                }
                update { $0.noteOpened(app.id) }
                writeWidgetData()
                if inSwitcher {
                    try await Switcher.shared.prepare()
                    Switcher.shared.onError = { self.message = $0 }
                    let jit = app.needsJIT && withJIT
                    if let card { card.open(app, withJIT: jit) } else if !Cards.isOn { Switcher.shared.open(app, withJIT: jit) } else if await !Cards.open(app, withJIT: jit) {
                        // "Open without JIT" was the answer to the same question.
                        if Cards.vpnIsOff, jit || !app.needsJIT { needsVPN = app; Cards.showQuestion() } else { Cards.openInside(app, withJIT: jit) }
                    }
                } else {
                    if app.needsJIT, !withJIT { try JIT.skipOnce() }
                    await Switcher.shared.closeAll()
                    if !LiveContainer.launch(app.id) { message = "Could not start \(app.name)." }
                }
            } catch {
                JIT.turnOnMobileData()
                if let card { card.note(error.localizedDescription + "\n\nTap to try again.") } else { message = error.localizedDescription }
            }
        }
    }

    func open(_ url: URL) {
        if url.isFileURL { Task { await install(url) }; return }
        JIT.noteShortcutResult(url)
        guard let id = AppLink.app(in: url), id != "ui" else { return }
        // Only apps shown here: hidden and locked ones must go through LiveContainer's Face ID check.
        // A tap that starts XLauncher comes before the first refresh.
        if let app = apps.first(where: { $0.id == id }) ?? IPAApp.all().first(where: { $0.id == id }) {
            open(app)
            guard busy != nil else { return }
            openingFromIcon = app
            Task {
                while busy != nil { try? await Task.sleep(for: .seconds(0.05)) }
                if message == nil, jitProblem == nil, needsVPN == nil { try? await Task.sleep(for: .seconds(1)) } // the app fades in over it
                openingFromIcon = nil
            }
        } else { message = "That app is not installed." }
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
        LiveContainer.tweaks.removeAll(from: app.id)
        refresh()
    }

    // MARK: Tweaks

    /// Returns what the tweak needs but did not bring, or nil when it was not installed.
    @discardableResult
    func installTweak(_ deb: URL, for app: IPAApp, log: TweakLog = TweakLog()) async -> [String]? {
        guard hasCertificate else { importsCertificate = true; return nil }
        busy = "Adding \(deb.deletingPathExtension().lastPathComponent)"
        defer { busy = nil }
        let scoped = deb.startAccessingSecurityScopedResource()
        defer { if scoped { deb.stopAccessingSecurityScopedResource() } }
        do {
            let (tweak, missing) = try await LiveContainer.tweaks.install(deb, for: app.id, log: log)
            try app.set(Tweaks.key, app.id)
            if !tweak.apps.isEmpty, !tweak.apps.contains(app.bundleID), !tweak.apps.contains("com.apple.UIKit") {
                message = "\(tweak.name) was made for another app, so it may do nothing in \(app.name)."
            } else if !missing.isEmpty { message = "\(tweak.name) also needs \(missing.formatted()). Without it, it may not work." }
            return missing
        } catch {
            log.note("Error: \(error)")
            message = error.localizedDescription
            return nil
        }
    }

    func removeTweak(_ tweak: Tweak, from app: IPAApp) {
        attempt("Could not remove \(tweak.name)") { try LiveContainer.tweaks.remove(tweak.id, from: app.id) }
    }

    func setTweak(_ tweak: Tweak, on: Bool, for app: IPAApp) {
        attempt("Could not change \(tweak.name)") { try LiveContainer.tweaks.set(tweak.id, on: on, for: app.id) }
    }

    /// From iosxinject on the PC, which started XLauncher again for it: no app is open now.
    private func handle(_ request: DebugMode.TweakRequest) async {
        var answer = DebugMode.TweakAnswer(id: request.id)
        let log = TweakLog()
        log.note("\(request.action) in \(request.app)")
        defer { answer.log = log.lines; DebugMode.answer(answer) }
        guard let app = apps.first(where: { $0.id == request.app }) else { answer.error = "That app is not installed."; return }
        if request.action == "install" {
            let deb = DebugMode.dropFolder.appending(path: URL(filePath: request.file ?? "").lastPathComponent)
            defer { try? FileManager.default.removeItem(at: deb) }
            guard let missing = await installTweak(deb, for: app, log: log) else {
                answer.error = message ?? "Import the certificate in XLauncher first."
                message = nil
                return
            }
            answer.warnings = missing.map { "It also needs \($0), which is not in the file." }
        } else {
            guard let tweak = LiveContainer.tweaks.all(for: app.id).first(where: { $0.id == request.tweak }) else { answer.error = "That tweak is not installed."; return }
            if request.action == "remove" { removeTweak(tweak, from: app) } else { setTweak(tweak, on: request.action == "on", for: app) }
            answer.error = message
        }
        message = nil
        if answer.error == nil { open(app) }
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

    /// The computer's xlauncher (tools/installer/src/phone.rs) leaves its certificate here after an install.
    private func certificateFromPC() {
        let file = sharedFolder.appending(path: "certificate.p12")
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        if let problem = XLImportCertificate(data, "XLauncher") { message = "The certificate from the computer: \(problem)" } else { hasCertificate = true }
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

    // MARK: Widget

    private static func png(_ app: IPAApp, scale: CGFloat = 3) -> Data? {
        let renderer = ImageRenderer(content: AppIcon(app: app, size: 60))
        renderer.scale = scale
        renderer.isOpaque = true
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
