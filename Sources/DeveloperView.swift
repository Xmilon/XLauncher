import OSLog
import SwiftUI

/// Settings > Developer, shown only while the Developer switch is on.
struct DeveloperView: View {
    let launcher: Launcher
    @State private var warnsAboutDebug = false
    @State private var reinstall: String?
    @State private var stats = Developer.showsStats
    @State private var crashes: IPAApp?

    var body: some View {
        List {
            Group {
                switches
                screens
                actions
            }
            .clearRows()
        }
        .onBackdrop()
        .navigationTitle("Developer")
        .alert("Crash \(crashes?.name ?? "")?", isPresented: Binding(get: { crashes != nil }, set: { if !$0 { crashes = nil } }), presenting: crashes) { app in
            Button("Open and crash", role: .destructive) {
                Developer.crashOnce(app)
                launcher.open(app)
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("\($0.name) opens and crashes 3 seconds later, to test what happens then. Anything it has not saved is lost.") }
    }

    private var switches: some View {
        Section {
            Toggle(isOn: Binding(get: { launcher.debugMode }, set: { if $0 { warnsAboutDebug = true } else { launcher.setDebugMode(false) } })) {
                Label("Debug mode", systemImage: "ladybug.fill")
            }
            .alert("Turn on debug mode?", isPresented: $warnsAboutDebug) {
                Button("Turn on at my own risk", role: .destructive) { launcher.setDebugMode(true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("While this iPhone is connected by USB, the trusted PC can see the screen, tap, type, open apps and copy files. That includes anything private on screen. Turn it off when you are done.")
            }
            Toggle(isOn: $stats) { Label("Show stats", systemImage: "gauge.with.dots.needle.67percent") }
                .onChange(of: stats) {
                    Developer.showsStats = stats
                    Developer.sync(launcher.apps)
                }
        } footer: { Text("Debug mode lets tools/phone control this iPhone. Show stats puts a box with live numbers over every app; it shows from the next time an app opens.") }
    }

    private var screens: some View {
        Section {
            NavigationLink { MonitorView() } label: { Label("Monitor", systemImage: "waveform.path.ecg") }
            NavigationLink { DebugInfoView(launcher: launcher) } label: { Label("Debug info", systemImage: "info.circle") }
            NavigationLink { LogsView(apps: launcher.apps) } label: { Label("Logs", systemImage: "text.alignleft") }
            NavigationLink {
                LogText(title: "Last JIT log") { (try? String(contentsOf: JIT.log, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 } ?? "No log yet. Open an app with JIT first." }
            } label: { Label("Last JIT log", systemImage: "doc.text") }
            NavigationLink { TestAppsView(launcher: launcher) } label: { Label("Test apps", systemImage: "testtube.2") }
        }
    }

    private var actions: some View {
        Section {
            Button("Open LiveContainer's interface", systemImage: "shippingbox") { launcher.showLiveContainer() }
            Button("Restart XLauncher", systemImage: "arrow.clockwise") { launcher.restart() }
            Button("Reinstall this version", systemImage: "arrow.down.app") {
                reinstall = "Starting"
                Task {
                    do { try await SelfUpdate.reinstallThisVersion { text in Task { @MainActor in reinstall = text } } }
                    catch { reinstall = error.localizedDescription }
                }
            }
            if let reinstall { Text(reinstall).font(.footnote).foregroundStyle(.secondary) }
            Button("Clear the switcher's pictures", systemImage: "photo.stack") { Switcher.shared.clearSnapshots() }
            Menu {
                // An open app would only read the request the next time it starts.
                ForEach(launcher.apps.filter { !Switcher.shared.openIDs.contains($0.id) }) { app in Button(app.name) { crashes = app } }
            } label: { Label("Crash test", systemImage: "exclamationmark.triangle") }
        } footer: {
            Text("LiveContainer's interface has settings XLauncher does not show. Tap the floating button to come back. Restarting closes open apps.")
        }
    }
}

struct DebugInfoView: View {
    let launcher: Launcher

    var body: some View {
        let rows = DebugInfo.rows(launcher)
        List {
            ForEach(rows.indices, id: \.self) { LabeledContent(rows[$0].0, value: rows[$0].1) }
                .clearRows()
        }
        .onBackdrop()
        .navigationTitle("Debug info")
        .toolbar {
            ToolbarItem {
                Button("Copy all", systemImage: "doc.on.doc") { UIPasteboard.general.string = rows.map { "\($0.0): \($0.1)" }.joined(separator: "\n") }
            }
        }
    }
}

/// For bug reports, so never the UDID, team ID, certificate or pairing data.
@MainActor enum DebugInfo {
    static func rows(_ launcher: Launcher) -> [(String, String)] {
        var rows = [
            ("XLauncher", buildVersion),
            ("LiveContainer", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"),
            ("iOS", UIDevice.current.systemVersion),
            ("Device", Monitor.model),
            ("Signed until", launcher.signing?.expires.formatted(date: .abbreviated, time: .shortened) ?? "Unknown"),
            ("Certificate", launcher.hasCertificate ? "Imported" : "Missing"),
            ("JIT", JIT.isPaired ? "Paired" : "Not paired"),
            ("Debug mode", launcher.debugMode ? "On" : "Off"),
            ("Apps installed", "\(launcher.apps.count)"),
        ]
        let open = Switcher.shared.openApps
        if open.isEmpty { rows.append(("Open apps", "None")) }
        for (app, pid) in open {
            rows.append((app.name, "pid \(pid) · helper · " + (Developer.usage(of: app).map { "\($0.memory) MB" } ?? "memory not known yet")))
        }
        return rows
    }
}

struct LogsView: View {
    let apps: [IPAApp]

    var body: some View {
        List {
            Section {
                NavigationLink("XLauncher") { LogText(title: "XLauncher") { Self.ownLog() } }
                ForEach(apps.filter { Developer.output(of: $0) != nil }) { app in
                    NavigationLink(app.name) { LogText(title: app.name) { Developer.output(of: app).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" } }
                }
            } footer: { Text("An app's output is kept from the last time it opened while Developer was on.") }
            .clearRows()
            let crashes = Crashes.all()
            if !crashes.isEmpty {
                Section {
                    ForEach(crashes, id: \.self) { file in
                        let name = file.deletingPathExtension().lastPathComponent
                        NavigationLink(name) { LogText(title: name) { (try? String(contentsOf: file, encoding: .utf8)) ?? "" } }
                    }
                } header: { Text("Crashes") } footer: { Text("The last 20. Each says which tweaks the app had.") }
                .clearRows()
            }
        }
        .onBackdrop()
        .navigationTitle("Logs")
    }

    /// The last lines XLauncher's own process logged since it started.
    nonisolated static func ownLog() -> String {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            // Debug and info entries, and all of iOS's own, are mostly touch and layout chatter.
            let lines = try store.getEntries(matching: NSPredicate(format: "NOT subsystem BEGINSWITH 'com.apple.' AND NOT subsystem BEGINSWITH 'com.xlauncher'")).compactMap { $0 as? OSLogEntryLog }
                .filter { $0.level.rawValue >= OSLogEntryLog.Level.notice.rawValue }.suffix(500)
                .map { "\($0.date.formatted(date: .omitted, time: .standard)) [\($0.category)] \($0.composedMessage)" }
            return lines.isEmpty ? "Nothing logged yet." : lines.joined(separator: "\n")
        } catch { return "Could not read the log: \(error.localizedDescription)" }
    }
}

/// Text that may be long, loaded off the main thread, with Share.
struct LogText: View {
    let title: String
    let load: @Sendable () -> String
    @State private var text: String?

    var body: some View {
        ScrollView {
            Text(text ?? "Loading…").font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle(title)
        .toolbar { ToolbarItem { ShareLink(item: text ?? "") } }
        .task { text = await Task.detached(operation: load).value }
    }
}

/// Our sample apps, bundled by ./build.sh --test-apps.
struct TestAppsView: View {
    let launcher: Launcher
    private let ipas = ((try? FileManager.default.contentsOfDirectory(at: Bundle.main.bundleURL.appending(path: "TestApps"), includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "ipa" }.sorted { $0.lastPathComponent < $1.lastPathComponent }

    var body: some View {
        List {
            ForEach(ipas, id: \.self) { ipa in
                let name = ipa.deletingPathExtension().lastPathComponent
                LabeledContent(name) {
                    Button(launcher.apps.contains { $0.name == name } ? "Update" : "Install") { Task { await launcher.install(ipa) } }
                }
            }
            .clearRows()
        }
        .onBackdrop()
        .navigationTitle("Test apps")
        .overlay {
            if ipas.isEmpty {
                ContentUnavailableView("No test apps in this build", systemImage: "testtube.2",
                                       description: Text("Build with ./build.sh --test-apps, or send an app from the PC with tools/phone install."))
            }
        }
    }
}
