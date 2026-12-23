import UIKit

/// Settings > Open apps as: iOS cards. Each open app gets its own XLauncher window, so iOS shows it as its own card in the
/// app switcher. iOS opens more windows on an iPhone only for a trusted caller, so this uses the same link as JIT.
/// Once a card exists, switching to it needs nothing.
@MainActor enum Cards {
    static let key = "iosCards"
    static var isOn: Bool { Switcher.isOn && JIT.isPaired && UserDefaults.standard.bool(forKey: key) }

    /// Why the last app opened inside XLauncher instead, for Settings.
    static let problemKey = "iosCardsProblem"

    /// Session ID to app: iOS keeps cards after XLauncher stops, and a tap on one opens its app again.
    private static var apps: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "openCards") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "openCards") }
    }
    private static var switchers: [String: Switcher] = [:]
    /// The app the next new window is for.
    private static var pending: (app: IPAApp, withJIT: Bool)?

    private static var replaced: [String: UIWindowSceneDelegate] = [:]

    /// Until a window is on the screen for the first time since XLauncher started.
    private static var isColdStart = true
    /// A Home Screen icon's link started XLauncher, so its app opens and not XLauncher.
    private static var startedByLink = false
    static func launcherAppeared() { isColdStart = false }
    /// The card that shows XLauncher since the cold start. XLauncher's own card is then still in the app switcher too.
    private static var borrowed: String?

    static var all: [Switcher] { Array(switchers.values) }

    static func isCard(_ session: UISceneSession) -> Bool { apps[session.persistentIdentifier] != nil }

    /// Asked before a window is made: whether it is for an app or for XLauncher itself.
    static func claim(_ session: UISceneSession) -> Bool {
        if let pending { apps[session.persistentIdentifier] = pending.app.id }
        return isCard(session)
    }

    static func app(in session: UISceneSession) -> IPAApp? {
        apps[session.persistentIdentifier].flatMap { id in IPAApp.all().first { $0.id == id } }
    }

    // MARK: Opening

    /// False when iOS could not be reached: then the app opens inside XLauncher. An app that runs comes to the front.
    static func open(_ app: IPAApp, withJIT: Bool = false) async -> Bool {
        do {
            // The card on the screen has no running app: use it.
            if let front, let switcher = switchers[front.session.persistentIdentifier], switcher.openHere.isEmpty, Switcher.holding(app.id) == nil {
                apps[front.session.persistentIdentifier] = app.id
                switcher.open(app, withJIT: withJIT)
                return true
            }
            // Give the borrowed card back to an app: a new one would be the third.
            if let front, front.session.persistentIdentifier == borrowed, Switcher.holding(app.id) == nil {
                apps[front.session.persistentIdentifier] = app.id
                becomeCard(front)
                switchers[front.session.persistentIdentifier]?.open(app, withJIT: withJIT)
                return true
            }
            // iOS jumps only to a card whose window is loaded. After XLauncher restarted, older cards are not until they are
            // tapped, so the app gets a new one, and moves back if the older card is tapped later (appeared).
            let loaded = UIApplication.shared.connectedScenes.first { apps[$0.session.persistentIdentifier] == app.id }?.session
            pending = (app, withJIT)
            defer { pending = nil }
            try await PhoneControl.openWindow(loaded?.persistentIdentifier)
            for _ in 0..<60 where pending != nil { try? await Task.sleep(for: .seconds(0.05)) }
            if pending != nil { throw InstallError("iOS did not open a card.") }
            UserDefaults.standard.removeObject(forKey: problemKey)
            return true
        } catch {
            UserDefaults.standard.set(error.localizedDescription, forKey: problemKey)
            return false
        }
    }

    private static var front: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
    }

    /// Where an app opens when iOS cannot be reached: the window on the screen.
    static var visible: Switcher { front.flatMap { switchers[$0.session.persistentIdentifier] } ?? .shared }

    /// From an app's card back to XLauncher: its own window is the one without an app.
    static func showLauncher() async throws {
        let own = UIApplication.shared.connectedScenes.first { $0.session.role == .windowApplication && !isCard($0.session) }
        try await PhoneControl.openWindow(own?.session.persistentIdentifier)
    }

    static func leave(_ scene: UIWindowScene) { switchers[scene.session.persistentIdentifier]?.leaveCard() }

    // MARK: Windows

    static func connect(_ scene: UIWindowScene) {
        let id = scene.session.persistentIdentifier
        let switcher = switchers[id] ?? Switcher()
        switchers[id] = switcher
        switcher.attach(to: scene)
    }

    /// On screen: starts its app, or takes it over from the app's other card.
    static func appeared(_ scene: UIWindowScene) {
        let id = scene.session.persistentIdentifier
        // iOS brings the window used last for a tap on XLauncher's icon, and does not say what was tapped.
        // So the first one is always XLauncher, also when it was this card that was tapped.
        let isFirst = isColdStart
        isColdStart = false
        guard let app = app(in: scene.session), isOn || switchers[id]?.openHere.isEmpty == false, !isFirst || startedByLink || pending != nil else {
            if isFirst, isCard(scene.session) { borrowed = id }
            showLauncher(in: scene)
            return
        }
        if switchers[id] == nil { connect(scene) }
        let asked = pending?.app.id == app.id ? pending : nil
        if asked != nil { pending = nil }
        guard let switcher = switchers[id], switcher.openHere.isEmpty else { return }
        if let other = switchers.first(where: { $0.value.openHere.contains(app.id) }) {
            switchers[other.key] = nil
            switchers[id] = other.value
            other.value.attach(to: scene)
        } else if let asked { switcher.open(asked.app, withJIT: asked.withJIT) } else { Launcher.shared.open(app, in: switcher) }
    }

    /// For a card without an app: iOS may bring it up when XLauncher's icon is tapped, so it must never stay empty.
    static func showLauncher(in scene: UIWindowScene) {
        let id = scene.session.persistentIdentifier
        apps[id] = nil
        switchers[id] = nil
        clear(scene)
        let launcher = LauncherScene()
        scene.delegate = launcher
        replaced[id] = launcher // in case the scene does not keep it
        launcher.show(in: scene)
    }

    /// iOS keeps the windows a scene had, which would cover the new one.
    private static func clear(_ scene: UIWindowScene) {
        for window in scene.windows {
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private static func becomeCard(_ scene: UIWindowScene) {
        if borrowed == scene.session.persistentIdentifier { borrowed = nil }
        clear(scene)
        let card = CardScene()
        scene.delegate = card
        replaced[scene.session.persistentIdentifier] = card // in case the scene does not keep it
        connect(scene)
    }

    static func reopen(_ scene: UIWindowScene) {
        guard let switcher = switchers[scene.session.persistentIdentifier], let app = app(in: scene.session) else { return }
        switcher.note("")
        Launcher.shared.open(app, in: switcher)
    }

    /// A link started XLauncher, and iOS brought the window used last. Nothing runs in it yet, so it is for the link's app.
    static func use(_ session: UISceneSession, for app: String) {
        guard switchers[session.persistentIdentifier]?.openHere.isEmpty != false, IPAApp.all().contains(where: { $0.id == app }) else { return }
        apps[session.persistentIdentifier] = app
        startedByLink = true
    }

    /// A Home Screen icon started XLauncher in its own window: that window becomes the app's card, so there is no second one.
    /// Also for a card that was XLauncher's window before, because iOS keeps a window's first delegate.
    static func takeOver(_ scene: UIWindowScene, for app: String?) -> Bool {
        guard isOn else { return false }
        if isColdStart, let app { use(scene.session, for: app) }
        guard isCard(scene.session) else { return false }
        becomeCard(scene)
        return true
    }

    /// Its card was swiped away, which closes an app. iOS says so at once, but goes on listing the session as open, and even
    /// brings it back at the next start. So forget its app here, or that start would open the app instead of XLauncher.
    static func discarded(_ id: String) {
        apps[id] = nil
        switchers.removeValue(forKey: id)?.closeHere()
    }
}

final class CardScene: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        if options.shortcutItem != nil { Cards.showLauncher(in: scene); return }
        // A card from before the user chose another way in Settings: XLauncher, and apps open inside it.
        if !Cards.isOn {
            Cards.showLauncher(in: scene)
            options.urlContexts.forEach { Launcher.shared.open($0.url) }
            return
        }
        Cards.connect(scene)
        for link in options.urlContexts.map(\.url) {
            if let app = AppLink.app(in: link) { Cards.use(session, for: app) } else { DispatchQueue.main.async { Launcher.shared.open(link) } }
        }
    }

    // A Home Screen icon's link goes to whichever window was used last.
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { contexts.forEach { Launcher.shared.open($0.url) } }

    // Show XLauncher, from holding XLauncher's icon (build.sh). A tap on the icon brings the card used last.
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        Cards.leave(scene)
        return true
    }

    func sceneWillEnterForeground(_ scene: UIScene) { if let scene = scene as? UIWindowScene { Cards.appeared(scene) } }
    func sceneDidDisconnect(_ scene: UIScene) { Cards.discarded(scene.session.persistentIdentifier) }
}
