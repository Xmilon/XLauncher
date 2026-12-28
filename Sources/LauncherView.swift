import SwiftUI

struct LauncherView: View {
    @State private var launcher = Launcher.shared
    @AppStorage("reminders") private var reminders = false
    @AppStorage("theme") private var theme = ThemeColor.standard
    @AppStorage(Renewal.askedKey) private var askedRenewal = false
    @State private var signsIn = false
    @State private var setsUpVPN = false

    var body: some View {
        dialogs
            .overlay {
                if let app = launcher.openingFromIcon {
                    AppIcon(app: app, size: 90).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black).ignoresSafeArea()
                        .accessibilityLabel("Opening \(app.name)")
                } else if let busy = launcher.busy { BusyView(text: busy) }
            }
            .task {
                // A renewal moves the expiry date, so move the reminders with it.
                if reminders { _ = await Reminders.set(true, expires: launcher.signing?.expires) }
            }
            .task {
                // Apps kept open in the switcher write news while XLauncher is running.
                while (try? await Task.sleep(for: .seconds(60))) != nil { launcher.writeWidgetData() }
            }
    }

    private var dialogs: some View {
        tabs
            .tint(theme.color)
            .sheet(isPresented: $launcher.offerIcons) { HomeScreenView() }
            .sheet(isPresented: $launcher.importsCertificate) { CertificateView(launcher: launcher) }
            .sheet(isPresented: Bindable(Updater.shared).showsUpdate) { UpdateView() }
            .alert(launcher.message ?? "", isPresented: showsMessage) {}
            .alert("Could not turn on JIT", isPresented: showsJITProblem, presenting: launcher.jitProblem) { problem in
                Button("Open without JIT") { launcher.open(problem.app, withJIT: false) }
                Button("Open Clash Mi") { UIApplication.shared.open(JIT.clashMiConnect) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("\($0.reason)\n\nSettings > JIT shows what is missing.") }
            .alert("Clash Mi is off", isPresented: Binding(get: { launcher.needsVPN != nil }, set: { if !$0 { launcher.needsVPN = nil } }), presenting: launcher.needsVPN) { app in
                if UIApplication.shared.canOpenURL(JIT.clashMiConnect) {
                    Button("Open Clash Mi") { UIApplication.shared.open(JIT.clashMiConnect) }
                } else { Button("Set up") { setsUpVPN = true } }
                Button("Open inside XLauncher") { Cards.openInside(app, withJIT: app.needsJIT) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("iOS cards need its VPN. Turn it on, or open the app inside XLauncher this time.") }
            .sheet(isPresented: $setsUpVPN) { NavigationStack { JITView() } }
            .alert("Close your open apps?", isPresented: Binding(get: { launcher.closesOthers != nil }, set: { _ in }), presenting: launcher.closesOthers) { app in
                Button("Open \(app.name)", role: .destructive) { launcher.open(app) }
                Button("Cancel", role: .cancel) { launcher.closesOthers = nil }
            } message: { _ in Text("Open apps is set to One at a time in Settings.") }
            .alert("Renew automatically?", isPresented: asksRenewal) {
                Button("Sign in") { askedRenewal = true; signsIn = true }
                Button("Not now", role: .cancel) { askedRenewal = true }
            } message: {
                Text("XLauncher can renew itself every week, without the PC. Your Apple account stays on this iPhone. A helper server makes the device data Apple asks for: it sees that data, not your password. You can turn it off any time in the Updater.")
            }
            .sheet(isPresented: $signsIn) { SignInView() }
    }

    /// Once, after the certificate is in, and never again after either answer.
    private var asksRenewal: Binding<Bool> {
        Binding(get: { !askedRenewal && launcher.hasCertificate && Renewal.shared.appleID == nil && launcher.message == nil && !launcher.offerIcons },
                set: { if !$0 { askedRenewal = true } })
    }

    private var showsJITProblem: Binding<Bool> {
        Binding(get: { launcher.jitProblem != nil }, set: { if !$0 { launcher.jitProblem = nil } })
    }

    private var tabs: some View {
        TabView {
            Tab("Apps", systemImage: "square.grid.2x2.fill") { AppsView(launcher: launcher) }
            Tab("Settings", systemImage: "gearshape.fill") { SettingsView(launcher: launcher, reminders: $reminders, theme: $theme) }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }

    private var showsMessage: Binding<Bool> {
        Binding(get: { launcher.message != nil }, set: { if !$0 { launcher.message = nil } })
    }
}

private struct BusyView: View {
    let text: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text(text).font(.headline).multilineTextAlignment(.center)
            }
            .padding(28)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .padding(40)
        }
    }
}

struct ActivityView: View {
    let log: [LogEntry]

    var body: some View {
        List(log) { entry in
            HStack(spacing: 12) {
                tile(entry.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.text)
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .clearRows()
        }
        .onBackdrop()
        .overlay { if log.isEmpty { ContentUnavailableView("No activity", systemImage: "clock") } }
        .navigationTitle("Activity")
    }

    private func tile(_ kind: LogEntry.Kind) -> SymbolTile {
        switch kind {
        case .installed: SymbolTile(symbol: "plus", color: .green)
        case .uninstalled: SymbolTile(symbol: "trash", color: .red)
        case .renewed: SymbolTile(symbol: "arrow.clockwise", color: .indigo)
        case .icons: SymbolTile(symbol: "apps.iphone", color: .blue)
        case .backup: SymbolTile(symbol: "square.and.arrow.up", color: .orange)
        case .restored: SymbolTile(symbol: "square.and.arrow.down", color: .teal)
        case .updated: SymbolTile(symbol: "arrow.down.app", color: .purple)
        }
    }
}
