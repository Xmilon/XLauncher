import SwiftUI
import UniformTypeIdentifiers

struct AppDetailView: View {
    let launcher: Launcher
    @State var app: IPAApp
    @Environment(\.dismiss) private var dismiss
    @State private var permissions: [String: Bool] = [:]
    @State private var size: Int64?
    @State private var backup: URL?
    @State private var savingBackup = false
    @State private var choosingBackup = false
    @State private var confirmingRestore = false
    @State private var tweaks: [Tweak] = []
    @State private var choosingTweak = false
    @State private var removing: Tweak?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    header
                    jit
                    tweakSection
                    permissionSection
                    data
                }
                .clearRows()
            }
            .onBackdrop()
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                permissions = AppPermissions.read(app.id)
                tweaks = LiveContainer.tweaks.all(for: app.id)
                let folders = [app.bundle] + app.containers
                size = await Task.detached { folders.reduce(0) { $0 + Self.size(of: $1) } }.value
            }
        }
    }

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                AppIcon(app: app, size: 60).clipShape(.rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.title3.bold())
                    Text("Version \(app.version)").font(.subheadline).foregroundStyle(.secondary)
                    Text(app.bundleID).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }

    private var jit: some View {
        Section {
            Toggle(isOn: Binding(get: { app.needsJIT }, set: { on in
                launcher.setJIT(on, for: app)
                app = launcher.apps.first { $0.id == app.id } ?? app
            })) { Label("Open with JIT", systemImage: "bolt.fill") }
        } footer: {
            Text((app.suggestsJIT ? "Suggested for this app. " : "") + "Makes emulators and some games much faster. The app has to support it, and the loopback VPN must be on.")
        }
    }

    private var tweakSection: some View {
        Section {
            ForEach(tweaks) { tweak in
                Toggle(isOn: Binding(get: { tweak.isOn }, set: {
                    launcher.setTweak(tweak, on: $0, for: app)
                    tweaks = LiveContainer.tweaks.all(for: app.id)
                })) {
                    Text(tweak.name)
                    Text([tweak.version, tweak.author].filter { !$0.isEmpty }.joined(separator: " · "))
                    if !tweak.about.isEmpty { Text(tweak.about) }
                }
                .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { removing = tweak } }
                .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { removing = tweak } }
            }
            Button("Add a tweak (.deb)", systemImage: "puzzlepiece.extension") { choosingTweak = true }
                .fileImporter(isPresented: $choosingTweak, allowedContentTypes: [UTType(filenameExtension: "deb") ?? .data]) { result in
                    switch result {
                    case .success(let url): Task {
                        await launcher.installTweak(url, for: app)
                        tweaks = LiveContainer.tweaks.all(for: app.id)
                    }
                    case .failure(let error): launcher.message = error.localizedDescription
                    }
                }
                .alert("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { tweak in
                    Button("Remove", role: .destructive) {
                        launcher.removeTweak(tweak, from: app)
                        tweaks = LiveContainer.tweaks.all(for: app.id)
                    }
                } message: { _ in Text("\(app.name) keeps its data.") }
        } header: { Text("Tweaks") } footer: {
            Text((launcher.openIDs.contains(app.id) ? "\(app.name) is open: close it and open it again to see changes here. " : "")
                 + "A tweak changes how the app looks or works, and can see everything the app can. Only add ones you trust. Swipe one left to remove it.")
        }
    }

    private var permissionSection: some View {
        Section {
            ForEach(AppPermissions.all, id: \.0) { id, name, symbol in
                Picker(selection: Binding(get: { permissions[id] }, set: {
                    launcher.setPermission(id, $0, for: app)
                    permissions = AppPermissions.read(app.id)
                })) {
                    Text("Ask").tag(Bool?.none)
                    Text("Allow").tag(Bool?.some(true))
                    Text("Don't allow").tag(Bool?.some(false))
                } label: { Label(name, systemImage: symbol) }
            }
        } header: { Text("Permissions") } footer: {
            Text("Works for normal apps. A malicious app could get around this, so only install apps you trust.")
        }
    }

    private var data: some View {
        Section("Data") {
            LabeledContent("Size", value: size?.formatted(.byteCount(style: .file)) ?? "Calculating")
            Button("Back up data", systemImage: "square.and.arrow.up") {
                Task {
                    backup = await launcher.makeBackup(of: app)
                    savingBackup = backup != nil
                }
            }
            .fileMover(isPresented: $savingBackup, file: backup) { launcher.backupSaved(app, $0) }
            Button("Restore a backup", systemImage: "square.and.arrow.down") { confirmingRestore = true }
                .alert("Restore a backup?", isPresented: $confirmingRestore) {
                    Button("Choose file", role: .destructive) { choosingBackup = true }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("This replaces \(app.name)'s current data.") }
                .fileImporter(isPresented: $choosingBackup, allowedContentTypes: [.zip]) { result in
                    switch result {
                    case .success(let url): Task { await launcher.restore(app, from: url) }
                    case .failure(let error): launcher.message = error.localizedDescription
                    }
                }
        }
    }

    nonisolated private static func size(of folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}
