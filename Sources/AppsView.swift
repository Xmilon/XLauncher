import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    let launcher: Launcher
    @State private var removing: IPAApp?
    @State private var showing: IPAApp?
    @State private var importing = false
    @State private var showsUpdater = false
    @AppStorage("keepAppsOpen") private var keepAppsOpen = true
    @AppStorage(Cards.key) private var iosCards = false // iOS's own app switcher shows them then

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let release = Updater.shared.available { UpdateCard(release: release) } else {
                        Button { showsUpdater = true } label: { RenewalCard(signing: launcher.signing, compact: true) }.buttonStyle(.plain)
                    }
                    if !launcher.hasCertificate { setup }
                    apps
                    if launcher.developer { developerApps }
                }
                .padding()
            }
            .background(Backdrop())
            .navigationTitle("XLauncher")
            .toolbar {
                if keepAppsOpen, !iosCards { ToolbarItem(placement: .primaryAction) { Button("Open apps", systemImage: "square.grid.2x2") { Switcher.shared.showOverview() } } }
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
            Text("Import your signing certificate, so iOS lets XLauncher run the apps you install. Or run xlauncher renew on the computer, which does it for you.").font(.subheadline).foregroundStyle(.secondary)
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
                agentTile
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

    private var agentTile: some View {
        Button { Agent.shared.show() } label: {
            VStack(spacing: 8) {
                AgentIcon(size: 68).shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                Text("Agent").font(.caption.weight(.medium)).lineLimit(1)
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
                HStack(spacing: 4) {
                    if launcher.openIDs.contains(app.id) { Circle().fill(.green).frame(width: 6, height: 6).accessibilityLabel("Open") }
                    Text(app.name).font(.caption.weight(.medium)).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open", systemImage: "arrow.up.forward.app") { launcher.open(app) }
            if launcher.openIDs.contains(app.id) { Button("Close", systemImage: "xmark") { Switcher.close(app.id) } }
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
    /// One line, while there is nothing to do.
    var compact = false

    var body: some View {
        if compact, let signing, signing.expires.timeIntervalSinceNow > 3 * 86400 {
            HStack(spacing: 12) {
                ring(signing, size: 26, line: 4)
                Text("\(Int(signing.expires.timeIntervalSinceNow / 86400)) days left").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(Renewal.shared.appleID == nil ? "Renew by \(signing.expires.formatted(.dateTime.day().month()))" : "Renews itself").font(.footnote).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .glassEffect(.regular, in: .capsule)
        } else { full }
    }

    private var full: some View {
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

    private func ring(_ signing: SigningInfo, size: CGFloat = 84, line: CGFloat = 9) -> some View {
        let left = max(0, signing.expires.timeIntervalSinceNow)
        let total = max(1, signing.expires.timeIntervalSince(signing.signed))
        let color: Color = left < 86400 ? .red : left < 3 * 86400 ? .orange : .green
        return ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: line)
            Circle().trim(from: 0, to: min(1, left / total))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if size > 50 { VStack(spacing: 0) {
                Text(String(Int(left / 86400))).font(.system(.title, design: .rounded).bold())
                Text("days").font(.caption2).foregroundStyle(.secondary)
            } }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
