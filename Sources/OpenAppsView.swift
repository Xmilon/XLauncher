import SwiftUI

/// How open apps are kept, stored as the two switches it is made of.
enum OpenApps: CaseIterable {
    case inApp, one, iosCards

    init(keepsOpen: Bool, iosCards: Bool) { self = !keepsOpen ? .one : iosCards ? .iosCards : .inApp }

    var name: String {
        switch self {
        case .iosCards: "iOS cards"
        case .inApp: "In-app cards"
        case .one: "One at a time"
        }
    }

    var symbol: String {
        switch self {
        case .iosCards: "square.on.square"
        case .inApp: "square.grid.2x2"
        case .one: "square"
        }
    }

    var about: String {
        switch self {
        case .iosCards: "Experimental. Each app gets its own card in the iPhone's app switcher. Extra cards can stay behind. Needs the JIT setup."
        case .inApp: "Apps stay open inside XLauncher, and iOS shows one card for all. Works without any setup."
        case .one: "Opening an app closes the one before. Uses the least memory."
        }
    }
}

struct OpenAppsView: View {
    @AppStorage("keepAppsOpen") private var keepAppsOpen = true
    @AppStorage(Cards.key) private var iosCards = false
    @AppStorage(Cards.problemKey) private var problem: String?
    @AppStorage("swipeForApps") private var swipeForApps = false
    @State private var isPaired = JIT.isPaired
    @State private var checking: String?
    @State private var isReady = false
    @State private var vpnIsOff = false

    private var chosen: OpenApps { OpenApps(keepsOpen: keepAppsOpen, iosCards: iosCards) }

    var body: some View {
        List {
            Group {
                Section {
                    ForEach(OpenApps.allCases, id: \.self) { choice in
                        Button {
                            keepAppsOpen = choice != .one
                            iosCards = choice == .iosCards
                            if choice == .iosCards { check() }
                        } label: { row(choice) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(choice == chosen ? .isSelected : [])
                    }
                } footer: { Text("Applies to the next app you open.") }
                if chosen == .iosCards { status } else { Section {
                    Picker(selection: $swipeForApps) {
                        Text("Icon").tag(false)
                        Text("Side swipe").tag(true)
                    } label: { Label("Way back", systemImage: "hand.draw") }
                        .onChange(of: swipeForApps) { Switcher.shareSwipeChoice() }
                } footer: {
                    Text(chosen == .inApp
                         ? "Shows your open apps from inside an app. Icon: tap the small icon at the top. Side swipe: from the right edge, or from the USB port's end when the iPhone lies sideways."
                         : "Returns to XLauncher from inside an app. Icon: tap the small icon at the top. Side swipe: from the right edge, or from the USB port's end when the iPhone lies sideways.")
                } }
            }
            .clearRows()
        }
        .onBackdrop()
        .navigationTitle("Open apps")
        .onAppear { isPaired = JIT.isPaired }
        .task { await checkVPN() }
        // On the way back from Clash Mi. scenePhase does not change in a window made with UIKit.
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in Task { await checkVPN() } }
    }

    private func row(_ choice: OpenApps) -> some View {
        HStack(spacing: 14) {
            Image(systemName: choice.symbol).font(.title3).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(choice.name).font(.headline)
                Text(choice.about).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: choice == chosen ? "checkmark.circle.fill" : "circle").font(.title3)
                .foregroundStyle(choice == chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)).accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }

    private var status: some View {
        Section {
            if !isPaired {
                Label("The JIT setup is missing. Until then apps open inside XLauncher.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                NavigationLink("Set up JIT") { JITView() }
            } else {
                if let checking {
                    HStack(spacing: 12) { ProgressView(); Text(checking) }
                } else if vpnIsOff {
                    Label(JIT.vpnIsOff, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    if UIApplication.shared.canOpenURL(JIT.clashMiConnect) {
                        Button("Open Clash Mi", systemImage: "arrow.up.forward.app") { UIApplication.shared.open(JIT.clashMiConnect) }
                    } else { NavigationLink("Set up") { JITView() } }
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if isReady {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Button("Check now", systemImage: "arrow.clockwise") { check() }.disabled(checking != nil)
            }
        } header: { Text("iOS cards") } footer: {
            Text("Opening an app needs the loopback VPN on, and Wi-Fi or Mobile Data off. Switching between open cards needs neither. If the VPN is off, XLauncher asks what to do. If iOS can't be reached for another reason, the app opens inside XLauncher.\n\nTo get back here from an app, swipe in from the left or right edge, or hold XLauncher's icon and tap Show XLauncher. Swipe a card away to close its app. iOS calls every card XLauncher, so each shows its app's own name and icon too.")
        }
    }

    private func checkVPN() async {
        let wasOff = vpnIsOff
        vpnIsOff = await !JIT.hasVPN()
        if wasOff, !vpnIsOff { problem = nil }
    }

    private func check() {
        guard isPaired, checking == nil else { return }
        checking = "Checking"
        problem = nil
        Task {
            defer { checking = nil }
            do {
                try await JIT.prepare { text in Task { @MainActor in if checking != nil { checking = text } } }
                isReady = true
                vpnIsOff = false
            } catch { problem = error.localizedDescription }
        }
    }
}
