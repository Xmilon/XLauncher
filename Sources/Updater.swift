import BackgroundTasks
import SwiftUI
import UserNotifications

/// New versions of XLauncher from its GitHub releases: checked at every start, every 15 minutes while XLauncher runs,
/// and whenever iOS lets it refresh in the background, which iOS decides. Installing is SelfUpdate's job.
@MainActor @Observable final class Updater {
    static let shared = Updater()
    nonisolated static let taskID = "xlauncher.update-check"
    /// Developer tools can point this at a test server, in the same shape as GitHub's answer.
    static let sourceKey = "updateSource"
    static let defaultSource = "https://api.github.com/repos/Xmilon/XLauncher/releases/latest"

    struct Release: Equatable {
        let version: String
        let notes: String
        let date: Date?
        let download: URL
        let size: Int
    }

    enum Step: Equatable { case idle, downloading(Double), installing(String), failed(String) }

    private(set) var latest: Release?
    private(set) var checked: Date?
    var step = Step.idle
    var showsUpdate = false
    private var timer: Timer?

    var available: Release? { latest.flatMap { Version.isNewer($0.version, than: buildVersion) ? $0 : nil } }

    static var source: URL {
        let text = UserDefaults.standard.string(forKey: sourceKey) ?? ""
        // ~/ is XLauncher's own folder, where tools/phone can copy a test release without any network.
        if text.hasPrefix("~/") { return URL(filePath: NSHomeDirectory()).appending(path: String(text.dropFirst(2))) }
        return URL(string: text).flatMap { $0.scheme == nil ? nil : $0 } ?? URL(string: defaultSource)!
    }

    /// Once, when XLauncher starts.
    func start() {
        Task { await check() }
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in Task { @MainActor in await Updater.shared.check() } }
        Self.scheduleBackgroundCheck()
    }

    func check() async {
        var request = URLRequest(url: Self.source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let release = Self.release(from: data, source: Self.source) else { return }
        latest = release
        checked = .now
        if let new = available, UserDefaults.standard.string(forKey: "notifiedVersion") != new.version {
            UserDefaults.standard.set(new.version, forKey: "notifiedVersion")
            await notify(new)
        }
    }

    /// GitHub's latest-release answer; the download is the asset named XLauncher.ipa.
    nonisolated static func release(from data: Data, source: URL) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let asset = (json["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == "XLauncher.ipa" }),
              let link = (asset["browser_download_url"] as? String).flatMap({ URL(string: $0, relativeTo: source)?.absoluteURL }) else { return nil }
        return Release(version: tag, notes: json["body"] as? String ?? "", date: (json["published_at"] as? String).flatMap { try? Date($0, strategy: .iso8601) },
                       download: link, size: asset["size"] as? Int ?? 0)
    }

    private func notify(_ release: Release) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "XLauncher \(release.version) is out"
        content.body = "Tap to download it and see what's new."
        content.sound = .default
        content.userInfo = ["XLauncherUpdate": true]
        try? await center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
    }

    /// Downloads, signs and installs the new version. iOS closes XLauncher when it installs, so success never comes back here.
    func install() async {
        guard let release = available, !isBusy else { return }
        do {
            step = .downloading(0)
            let folder = URL.temporaryDirectory.appending(path: "Update")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ipa = try await download(release.download, to: folder.appending(path: "XLauncher.ipa"))
            step = .installing("Unpacking")
            let unpacked = folder.appending(path: "Unpacked")
            try await LiveContainer.unpack(ipa, to: unpacked)
            let payload = unpacked.appending(path: "Payload")
            guard let app = try FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
            else { throw SelfUpdate.Failure(errorDescription: "The download has no app inside.") }
            UserDefaults.standard.set(release.version, forKey: "installingVersion")
            try await SelfUpdate.install(app) { text in Task { @MainActor in Updater.shared.step = .installing(text) } }
            step = .installing("Done. If XLauncher stays open, close it and open it again.")
        } catch {
            UserDefaults.standard.removeObject(forKey: "installingVersion")
            step = .failed(error.localizedDescription)
        }
    }

    var isBusy: Bool {
        switch step { case .downloading, .installing: true; default: false }
    }

    private func download(_ url: URL, to file: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let task = URLSession.shared.downloadTask(with: url) { temporary, response, error in
                guard let temporary, (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else {
                    continuation.resume(throwing: error ?? SelfUpdate.Failure(errorDescription: "The download failed."))
                    return
                }
                do {
                    try FileManager.default.moveItem(at: temporary, to: file)
                    continuation.resume(returning: file)
                } catch { continuation.resume(throwing: error) }
            }
            let progress = task.progress
            Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { timer in
                let going = MainActor.assumeIsolated { // scheduled on the main run loop
                    guard case .downloading = Updater.shared.step, !progress.isFinished else { return false }
                    Updater.shared.step = .downloading(progress.fractionCompleted)
                    return true
                }
                if !going { timer.invalidate() }
            }
            task.resume()
        }
    }

    /// The version that was being installed, once XLauncher runs it.
    static func takeFinishedUpdate() -> String? {
        guard let version = UserDefaults.standard.string(forKey: "installingVersion"), !Version.isNewer(version, than: buildVersion) else { return nil }
        UserDefaults.standard.removeObject(forKey: "installingVersion")
        return version
    }

    // MARK: Background

    /// In AppDelegate, before launching ends, as iOS requires.
    nonisolated static func registerBackgroundCheck() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated {
                scheduleBackgroundCheck()
                let work = Task {
                    await Updater.shared.check()
                    await Renewal.shared.renewIfDue()
                    task.setTaskCompleted(success: true)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    static func scheduleBackgroundCheck() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = .now + 15 * 60
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// On the Apps page instead of the renewal card while a new version waits.
struct UpdateCard: View {
    let release: Updater.Release
    /// Inside another sheet, which cannot open the update sheet on top.
    var open: () -> Void = { Updater.shared.showsUpdate = true }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 18) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 52)).foregroundStyle(.tint).symbolEffect(.pulse)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Update available").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("XLauncher \(release.version)").font(.title3.bold())
                    Text("Tap to see what's new").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .card()
    }
}

/// The download, the patch notes, and the way back when it fails.
struct UpdateView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            UpdateContent()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.disabled(Updater.shared.isBusy) } }
        }
        .interactiveDismissDisabled(Updater.shared.isBusy)
    }
}

struct UpdateContent: View {
    private var updater: Updater { .shared }

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let release = updater.available ?? updater.latest {
                        header(release)
                        progress
                        VStack(alignment: .leading, spacing: 10) {
                            Text("What's new").font(.headline)
                            Text(notes(release.notes)).font(.subheadline)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                    } else {
                        ContentUnavailableView("No update", systemImage: "checkmark.circle", description: Text("XLauncher \(buildVersion) is the newest."))
                    }
                }
                .padding()
            }
            .background(Backdrop())
            .navigationTitle("Update")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(updater.isBusy)
    }

    private func header(_ release: Updater.Release) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "arrow.down.app.fill").font(.system(size: 44)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text("XLauncher \(release.version)").font(.title2.bold())
                Text([release.date?.formatted(date: .abbreviated, time: .omitted), release.size > 0 ? release.size.formatted(.byteCount(style: .file)) : nil, "you have \(buildVersion)"]
                    .compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch updater.step {
            case .idle:
                Button { Task { await updater.install() } } label: { Label("Download and install", systemImage: "arrow.down.circle").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.large).disabled(updater.available == nil)
                Text("Your apps and their data stay. XLauncher closes by itself at the end; then open it again. Needs the loopback VPN, as JIT does.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .downloading(let fraction):
                ProgressView(value: fraction) { Text("Downloading") } currentValueLabel: { Text(fraction.formatted(.percent.precision(.fractionLength(0)))) }
            case .installing(let text):
                ProgressView { Text(text) }
            case .failed(let error):
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("You can still update from the PC: plug in the iPhone and install XLauncher as when renewing. Nothing is lost.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Try again") { updater.step = .idle; Task { await updater.install() } }.buttonStyle(.glass)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func notes(_ text: String) -> AttributedString {
        let text = text.isEmpty ? "No notes for this version." : text
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// Developer section: everything about updating and renewing in one place, with the day counter as the fallback.
struct UpdaterView: View {
    let launcher: Launcher
    @AppStorage(Updater.sourceKey) private var source = ""
    @State private var checking = false
    @State private var showsUpdate = false
    private var updater: Updater { .shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    RenewalCard(signing: launcher.signing)
                    AutoRenewalCard(signing: launcher.signing)
                    if let release = updater.available { UpdateCard(release: release) { showsUpdate = true } }
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("This version", value: buildVersion)
                        LabeledContent("Newest", value: updater.latest?.version ?? "Not checked")
                        if let checked = updater.checked { LabeledContent("Checked", value: checked.formatted(date: .omitted, time: .shortened)) }
                        Button(checking ? "Checking…" : "Check now", systemImage: "arrow.clockwise") {
                            checking = true
                            Task { await updater.check(); checking = false }
                        }
                        .buttonStyle(.glass).disabled(checking)
                    }
                    .card()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Update source").font(.headline)
                        TextField(Updater.defaultSource, text: $source).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote.monospaced())
                        Text("Empty: XLauncher's GitHub releases. For testing, a link to JSON in the same shape, or ~/ and a path in XLauncher's folder.").font(.footnote).foregroundStyle(.secondary)
                    }
                    .card()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("If updating here fails").font(.headline)
                        Text("Plug the iPhone into the PC and install XLauncher from there, as when renewing. Apps and data stay. Keep an eye on the days left above: they also tell whether automatic renewal works.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                }
                .padding()
            }
            .background(Backdrop())
            .navigationTitle("Updater")
            .navigationDestination(isPresented: $showsUpdate) { UpdateContent() }
        }
    }
}
