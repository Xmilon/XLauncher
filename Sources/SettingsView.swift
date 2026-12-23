import SwiftUI

extension AppUpdates {
    /// The picked folder. iOS remembers the permission in the bookmark, across restarts.
    static func folder(_ bookmark: Data?) -> URL? {
        var stale = false
        return bookmark.flatMap { try? URL(resolvingBookmarkData: $0, bookmarkDataIsStale: &stale) }
    }
}

struct SettingsView: View {
    let launcher: Launcher
    @Binding var reminders: Bool
    @Binding var theme: ThemeColor
    @AppStorage("keepAppsOpen") private var keepAppsOpen = true
    @AppStorage(Cards.key) private var iosCards = false
    @AppStorage(AppUpdates.folderKey) private var updateFolder: Data?
    @State private var picksFolder = false
    @State private var showsUpdater = false

    var body: some View {
        NavigationStack {
            List {
                Group {
                    running
                    homeScreen
                    appearance
                    reminderSection
                    appUpdates
                    developerSection
                    phone
                    credits
                }
                .clearRows()
            }
            .onBackdrop()
            .navigationTitle("Settings")
        }
    }

    private var appearance: some View {
        Section("Background color") {
            HStack {
                ForEach(ThemeColor.presets, id: \.self) { preset in
                    Button { theme = preset } label: {
                        Circle().fill(preset.color.gradient)
                            .overlay { if preset == theme { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color \(preset.rawValue)")
                    .accessibilityAddTraits(preset == theme ? .isSelected : [])
                }
            }
            ColorPicker("Custom color", selection: Binding(get: { theme.color }, set: { theme = ThemeColor($0) }), supportsOpacity: false)
        }
        .onChange(of: theme) { launcher.writeWidgetData() }
    }

    private var homeScreen: some View {
        Section {
            Button("Home Screen icons", systemImage: "apps.iphone") { launcher.offerIcons = true }
        } footer: {
            Text("Icons that open your apps directly.")
        }
    }

    private var reminderSection: some View {
        Section {
            Toggle("Remind me to renew", isOn: $reminders)
                .onChange(of: reminders) { _, on in
                    Task {
                        if await !Reminders.set(on, expires: launcher.signing?.expires) {
                            reminders = false
                            launcher.message = "Could not turn on reminders. Allow notifications for XLauncher in the Settings app."
                        }
                    }
                }
        } footer: { Text("3, 2 and 1 days before expiry. Open XLauncher once after renewing to move the reminders.") }
    }

    private var appUpdates: some View {
        Section {
            Button { picksFolder = true } label: {
                LabeledContent { Text(AppUpdates.folder(updateFolder)?.lastPathComponent ?? "Off") } label: { Label("Update apps from", systemImage: "arrow.down.app") }
            }
            .fileImporter(isPresented: $picksFolder, allowedContentTypes: [.folder]) { result in
                do {
                    let folder = try result.get()
                    let scoped = folder.startAccessingSecurityScopedResource()
                    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                    updateFolder = try folder.bookmarkData()
                    Task { await launcher.updateApps() }
                } catch { launcher.message = "Could not use this folder: \(error.localizedDescription)" }
            }
            if updateFolder != nil { Button("Turn off", role: .destructive) { updateFolder = nil } }
        } footer: {
            Text("Pick a folder, such as Downloads. When a newer .ipa of an app you have is in it, XLauncher installs it the next time you open it. The app keeps its data. Only pick a folder whose files you trust.")
        }
    }

    private var running: some View {
        Section {
            NavigationLink { OpenAppsView() } label: {
                LabeledContent { Text(OpenApps(keepsOpen: keepAppsOpen, iosCards: iosCards).name) } label: { Label("Open apps", systemImage: "square.on.square") }
            }
            Button { launcher.importsCertificate = true } label: {
                LabeledContent { Text(launcher.hasCertificate ? "Imported" : "Missing") } label: { Label("Certificate", systemImage: "signature") }
            }
            NavigationLink { JITView() } label: { Label("JIT", systemImage: "bolt.fill") }
            NavigationLink { PhoneControlView() } label: { Label("Phone control", systemImage: "hand.tap.fill") }
        } header: { Text("Running apps") }
    }

    private var developerSection: some View {
        Section {
            Toggle(isOn: Binding(get: { launcher.developer }, set: { launcher.developer = $0 })) { Label("Developer", systemImage: "hammer.fill") }
            NavigationLink { ActivityView(log: launcher.state.log) } label: { Label("Activity", systemImage: "clock.fill") }
            Button { showsUpdater = true } label: { Label("Updater", systemImage: "arrow.triangle.2.circlepath") }
                .sheet(isPresented: $showsUpdater) { UpdaterView(launcher: launcher) }
            if launcher.developer {
                NavigationLink { DeveloperView(launcher: launcher) } label: { Label("Developer tools", systemImage: "wrench.and.screwdriver.fill") }
            } else if launcher.debugMode {
                Button("Turn off debug mode", systemImage: "ladybug") { launcher.setDebugMode(false) }
            }
        } footer: { Text("Tools for testing apps and XLauncher itself. You do not need them to use apps.") }
    }

    private var phone: some View {
        Section("iPhone") {
            LabeledContent("iOS", value: UIDevice.current.systemVersion)
            if let free = try? documentsFolder
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage {
                LabeledContent("Free space", value: free.formatted(.byteCount(style: .file)))
            }
        }
    }

    private var credits: some View {
        Section("Credits") {
            Link(destination: URL(string: "https://github.com/Xmilon")!) {
                Label("Made by Xmilon", systemImage: "person.crop.circle.fill").font(.headline)
            }
            Link("Based on LiveContainer (AGPL-3.0)", destination: URL(string: "https://github.com/LiveContainer/LiveContainer")!)
            Link("JIT by StikJIT (MPL-2.0) and idevice (MIT)", destination: URL(string: "https://github.com/StikDebug/StikJIT")!)
            Link("Built with xtool", destination: URL(string: "https://github.com/xtool-org/xtool")!)
        }
    }
}
