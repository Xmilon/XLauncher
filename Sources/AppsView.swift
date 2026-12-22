import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    let launcher: Launcher
    @State private var removing: IPAApp?
    @State private var showing: IPAApp?
    @State private var importing = false
    @State private var showsUpdater = false
    @AppStorage("keepAppsOpen") private var keepAppsOpen = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let release = Updater.shared.available { UpdateCard(release: release) } else { RenewalCard(signing: launcher.signing) }
                    if !launcher.hasCertificate { setup }
                    apps
                    if launcher.developer { developerApps }
                }
                .padding()
            }
            .background(Backdrop())
            .navigationTitle("XLauncher")
            .toolbar {
                if keepAppsOpen { ToolbarItem(placement: .primaryAction) { Button("Open apps", systemImage: "square.grid.2x2") { Switcher.shared.showOverview() } } }
                ToolbarItem(placement: .primaryAction) { Button("Install an app", systemImage: "plus") { importing = true } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
                switch result {
                case .success(let url): Task { await launcher.install(url) }
                case .failure(let error): launcher.message = error.localizedDescription
                }
            }
            .sheet(item: $showing) { AppDetailView(launcher: launcher, app: $0) }
            .sheet(isPresented: $showsUpdater) { UpdaterView(launcher: launcher) }
            .alert("Uninstall \(removing?.name ?? "")?", isPresented: isRemoving, presenting: removing) { app in
                Button("Uninstall", role: .destructive) { launcher.uninstall(app) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("This deletes the app and its data from this iPhone.") }
        }
    }

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("One step left", systemImage: "signature").font(.title3.bold())
            Text("Import your signing certificate, so iOS lets XLauncher run the apps you install.").font(.subheadline).foregroundStyle(.secondary)
            Button("Import certificate") { launcher.importsCertificate = true }.buttonStyle(.glassProminent)
        }
        .card()
    }

    private var apps: some View {
        let apps = launcher.apps.filter { !$0.isDeveloper }
        return VStack(alignment: .leading, spacing: 16) {
            Text("Apps").font(.title3.bold())
            if apps.isEmpty {
                Text("Tap + to install an .ipa file.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                grid(apps)
                Text("Touch and hold an app for its settings.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .card()
    }

    private var developerApps: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Developer", systemImage: "hammer.fill").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 20) {
                updaterTile
                ForEach(launcher.apps.filter(\.isDeveloper)) { tile($0) }
            }
            Text("Only shown while Developer is on in Settings.").font(.footnote).foregroundStyle(.secondary)
        }
        .card()
    }

    private var updaterTile: some View {
        Button { showsUpdater = true } label: {
            VStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 68, height: 68).background(.tint, in: .rect(cornerRadius: 17))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                Text("Updater").font(.caption.weight(.medium)).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private func grid(_ apps: [IPAApp]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 20) { ForEach(apps) { tile($0) } }
    }

    private func tile(_ app: IPAApp) -> some View {
        Button { launcher.open(app) } label: {
            VStack(spacing: 8) {
                AppIcon(app: app)
                    .clipShape(.rect(cornerRadius: 17))
                    .overlay(alignment: .topTrailing) {
                        if app.needsJIT {
                            Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.white)
                                .padding(5).background(.orange.gradient, in: .circle).offset(x: 6, y: -6)
                                .accessibilityLabel("Uses JIT")
                        }
                    }
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                Text(app.name).font(.caption.weight(.medium)).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open", systemImage: "arrow.up.forward.app") { launcher.open(app) }
            Toggle(isOn: Binding(get: { app.needsJIT }, set: { launcher.setJIT($0, for: app) })) {
                Label("Use JIT", systemImage: "bolt.fill")
                Text(app.suggestsJIT ? "Suggested for this app" : "For emulators and games that need it")
            }
            if launcher.developer {
                Toggle(isOn: Binding(get: { app.isDeveloper }, set: { launcher.setDeveloper($0, for: app) })) { Label("Developer app", systemImage: "hammer.fill") }
            }
            Button("Settings", systemImage: "slider.horizontal.3") { showing = app }
            Button("Uninstall", systemImage: "trash", role: .destructive) { removing = app }
        }
    }
}

struct RenewalCard: View {
    let signing: SigningInfo?

    var body: some View {
        HStack(spacing: 18) {
            if let signing {
                ring(signing)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Time left").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(signing.expires, style: .relative).font(.title3.bold())
                    Text("Expires \(signing.expires.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(.secondary)
                    Text("Renewed \(signing.signed.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("Renewal date not available")
            }
        }
        .card()
    }

    private func ring(_ signing: SigningInfo) -> some View {
        let left = max(0, signing.expires.timeIntervalSinceNow)
        let total = max(1, signing.expires.timeIntervalSince(signing.signed))
        let color: Color = left < 86400 ? .red : left < 3 * 86400 ? .orange : .green
        return ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: 9)
            Circle().trim(from: 0, to: min(1, left / total))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(String(Int(left / 86400))).font(.system(.title, design: .rounded).bold())
                Text("days").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 84, height: 84)
        .accessibilityHidden(true)
    }
}
