import AppIntents
import UIKit

/// "Open App" in Shortcuts, for icons on the Home Screen. No web page, unlike an icon from a profile.
/// With iOS cards it runs in the background, so the app's own card comes up at once: a link would first show the card used last.
/// Otherwise it brings XLauncher's one card to the front and opens the app inside.
/// Sources/Metadata.appintents describes these types for iOS, as Xcode would. Keep it in step with any change here.
struct OpenApp: AppIntent {
    static let title: LocalizedStringResource = "Open App"
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    @Parameter(title: "App") var app: ShortcutApp

    @MainActor func perform() async throws -> some IntentResult {
        guard Cards.isOn else { try await openInside(); return .result() }
        if app.id == ShortcutApp.launcher.id {
            try await Cards.showLauncher()
            return .result()
        }
        guard let app = IPAApp.all().first(where: { $0.id == app.id }) else { throw InstallError("That app is not installed.") }
        if Switcher.holding(app.id) != nil {
            guard await Cards.open(app) else { throw InstallError("Could not switch to \(app.name). Its card is in the app switcher.") }
        } else {
            await notBusy() // or the tap is lost
            Launcher.shared.open(app)
            // iOS may pause XLauncher once this returns.
            await notBusy()
            // In the background no question can show, so Shortcuts says it.
            if Launcher.shared.needsVPN != nil, !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }) {
                Launcher.shared.needsVPN = nil
                throw InstallError(JIT.vpnIsOff + " Turn it on, then try again.")
            }
        }
        return .result()
    }

    @MainActor private func openInside() async throws {
        let launcher = Launcher.shared
        let app = IPAApp.all().first { $0.id == app.id }
        guard app != nil || self.app.id == ShortcutApp.launcher.id else { throw InstallError("That app is not installed.") }
        // Its icon instead of a flash of the Apps page.
        if let app, Switcher.holding(app.id) == nil { launcher.openingFromIcon = app }
        defer { if launcher.busy == nil { launcher.openingFromIcon = nil } }
        try await continueInForeground(alwaysConfirm: false)
        for _ in 0..<100 where !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }) { try await Task.sleep(for: .seconds(0.05)) }
        guard let app else { Switcher.shared.goHome(); return }
        await notBusy()
        launcher.open(AppLink.url(opening: app.id))
        // iOS may have stopped the app while XLauncher was away, which shows only now: open it again.
        try? await Task.sleep(for: .seconds(0.8))
        await notBusy()
        if Switcher.isOn, Switcher.holding(app.id) == nil, launcher.message == nil, launcher.jitProblem == nil { launcher.open(app) }
    }

    @MainActor private func notBusy() async {
        for _ in 0..<500 where Launcher.shared.busy != nil { try? await Task.sleep(for: .seconds(0.05)) }
    }
}

/// Lists every app ready-made under XLauncher in Shortcuts.
struct HomeIcons: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenApp(), phrases: ["Open \(\.$app) in \(.applicationName)"], shortTitle: "Open App", systemImageName: "square.grid.2x2.fill")
    }
}

struct ShortcutApp: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "App"
    static let defaultQuery = ShortcutAppQuery()
    static let launcher = ShortcutApp(id: "xlauncher", name: "XLauncher", icon: Bundle.main.url(forResource: "icon", withExtension: "png"))
    let id: String
    let name: String
    let icon: URL?
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: icon.flatMap { try? Data(contentsOf: $0) }.map { DisplayRepresentation.Image(data: $0) })
    }
}

struct ShortcutAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ShortcutApp] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    @MainActor func suggestedEntities() async throws -> [ShortcutApp] {
        [.launcher] + IPAApp.all().map { ShortcutApp(id: $0.id, name: $0.name, icon: $0.icon) }
    }
}
