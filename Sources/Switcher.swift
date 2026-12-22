import UIKit

/// Keeps normal apps open side by side, like workspaces: a bar of dots at the bottom switches between them
/// with a swipe, and the overview shows them as tiles above a dock with Home.
/// JIT apps too: XLauncher attaches the debugger to their process (JIT.attach).
@MainActor final class Switcher: UIViewController, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    static let shared = Switcher()
    /// Settings > Keep apps open. On until the user turns it off.
    static var isOn: Bool { UserDefaults.standard.object(forKey: "keepAppsOpen") as? Bool ?? true }
    /// Settings > Show open apps: a swipe from the side instead of the icon or bar.
    private static var usesSwipe: Bool { UserDefaults.standard.bool(forKey: "swipeForApps") }

    /// Apps that run alone, with Keep apps open off, cannot read XLauncher's settings, so Guest/BackButton.m looks for this file.
    static func shareSwipeChoice() {
        let file = sharedFolder.appending(path: "swipe-for-apps")
        if usesSwipe { FileManager.default.createFile(atPath: file.path, contents: nil) } else { try? FileManager.default.removeItem(at: file) }
    }

    @MainActor private final class Tile {
        let app: IPAApp
        let scene: XLScene
        let withJIT: Bool
        /// Holds the app's live view at full size; the overview only scales it.
        let view = UIView()
        let cover = UIView()
        let icon: UIImage?
        let title = UIStackView()
        let close = UIButton(configuration: .plain())
        /// The last picture of an app in the background, which draws nothing itself.
        var snapshot: UIView?

        init(app: IPAApp, scene: XLScene, withJIT: Bool) {
            self.withJIT = withJIT
            self.app = app
            self.scene = scene
            icon = app.icon.flatMap { UIImage(contentsOfFile: $0.path) } ?? UIImage(systemName: "app.fill")
        }
    }

    /// Once per start, before the first app opens here.
    func prepare() async throws {
        guard !isPrepared else { return }
        let error: String? = await withCheckedContinuation { continuation in
            XLRunHelper(["mode": "allow-signed"], { @Sendable _ in }, { @Sendable in continuation.resume(returning: $0) })
        }
        if let error { throw InstallError(error) }
        isPrepared = true
    }

    private var isPrepared = false
    var onError: ((String) -> Void)?
    var openIDs: [String] { tiles.map(\.app.id) }
    /// For Settings > Developer > Debug info.
    var openApps: [(app: IPAApp, pid: Int32)] { tiles.map { ($0.app, $0.scene.pid) } }
    private var tiles: [Tile] = []
    /// Apps given a moment to save before they stop. Opening one again now would start a second copy on the same data.
    private var closing: Set<String> = []
    private var current = 0
    /// What the screen turns to before an app that cannot start in the current orientation.
    private var turning: UIInterfaceOrientationMask?
    private var window: UIWindow?
    private(set) var isShown = false
    private var isOverview = false
    private var isActive = true
    private let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    private let header = UILabel()
    private let empty = UILabel()
    private let closeAll = UIButton(configuration: .glass())
    private let dock = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let dockApps = UIScrollView()
    private let dockRow = UIStackView()
    /// Takes the touches around the bar, which is too thin to hit. Not quite see-through, like the tile covers.
    private let pill = UIView()
    private let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private var dots: [UIView] = []
    private let barIcon = UIImageView()
    /// Around the icon, which clips its own corners and so cannot cast a shadow.
    private let barShadow = UIView()
    private var dimming: DispatchWorkItem?
    /// Takes the swipe at the side, and what follows the finger there.
    private let edge = UIView()
    /// The side with the USB port when the phone lies sideways, away from the island. Upright: the right, because the left is for going back in an app.
    private var edgeIsLeft: Bool { view.window?.windowScene?.effectiveGeometry.interfaceOrientation == .landscapeLeft }
    private let edgeBubble = UIImageView(image: UIImage(systemName: "square.grid.2x2.fill"))
    /// How far the apps follow the finger while it swipes sideways on the bar.
    private var swipe: CGFloat = 0
    /// Nil until the finger has moved enough to tell.
    private var swipesSideways: Bool?
    private lazy var haptic = UIImpactFeedbackGenerator(style: .light, view: view)
    /// Top of an app's keyboard, in screen points. The keyboard comes from the app's process, so only its notifications tell.
    private var keyboardTop = CGFloat.infinity
    private var laidOutSize = CGSize.zero
    private var laidOutLeft = false
    /// Lying the other way round keeps the size, so iOS does not ask for a new layout.
    private var turned: NSKeyValueObservation?

    private var accent: UIColor {
        let theme = UserDefaults.standard.string(forKey: "theme").flatMap(ThemeColor.init(rawValue:)) ?? .standard
        return UIColor(red: theme.red, green: theme.green, blue: theme.blue, alpha: 1)
    }

    // MARK: Opening and closing

    func open(_ app: IPAApp, withJIT: Bool = false) {
        if let index = tiles.firstIndex(where: { $0.app.id == app.id }) { current = index; show(overview: false); return }
        if closing.contains(app.id) { report("\(app.name) is still closing. Try again in a moment."); return }
        guard turning == nil else { return }
        showWindow()
        if fits(app.orientationMask) { start(app, withJIT: withJIT); return }
        // Turn first: games such as Terraria crash when their first frame is in an orientation they do not have.
        turning = app.orientationMask
        view.backgroundColor = .black
        turn()
        Task {
            for _ in 0..<30 where !fits(app.orientationMask) { try? await Task.sleep(for: .seconds(0.05)) }
            turning = nil
            view.backgroundColor = nil
            start(app, withJIT: withJIT)
        }
    }

    private func fits(_ mask: UIInterfaceOrientationMask) -> Bool {
        let isLandscape = view.bounds.width > view.bounds.height
        return !mask.isDisjoint(with: isLandscape ? .landscape : .portrait)
    }

    private func start(_ app: IPAApp, withJIT: Bool) {
        do { try JIT.announce(to: app, withJIT) } catch { report("Could not turn on JIT: \(error.localizedDescription)"); return }
        guard let container = app.containers.first?.lastPathComponent, let scene = XLScene(app: app.id, container: container) else {
            report("Could not open \(app.name).")
            return
        }
        let tile = Tile(app: app, scene: scene, withJIT: withJIT)
        if withJIT { scene.onStart = { [weak scene] in if let scene { JIT.attach(to: scene.pid, script: app.jitScript) } } }
        scene.onExit = { [weak self, weak tile] in if let tile { self?.close(tile) } }
        scene.onError = { [weak self, weak tile] message in
            if let tile { self?.close(tile) }
            self?.report("\(app.name) stopped: \(message)")
        }
        tiles.append(tile)
        setUp(tile)
        current = tiles.count - 1
        show(overview: false)
    }

    func showOverview() { show(overview: true) }

    /// The overview then shows apps in the background as they draw themselves, which is usually nothing.
    func clearSnapshots() {
        for tile in tiles {
            tile.snapshot?.removeFromSuperview()
            tile.snapshot = nil
        }
    }

    /// Before XLauncher's process restarts into another app, which would stop these without warning.
    func closeAll() async {
        guard !tiles.isEmpty else { return }
        tiles.forEach(close)
        try? await Task.sleep(for: .seconds(0.6))
    }

    func goHome() {
        guard isShown else { window?.isHidden = true; return } // an app that never started leaves the window open
        view.endEditing(true)
        isShown = false
        update()
        UIView.animate(withDuration: 0.25) { self.view.alpha = 0 } completion: { _ in
            guard !self.isShown else { return }
            self.window?.isHidden = true
        }
    }

    /// XLauncher's alerts show in its own window, below this one.
    private func report(_ message: String) {
        goHome()
        onError?(message)
    }

    private func show(overview: Bool) {
        showWindow()
        if overview { view.endEditing(true) }
        isShown = true
        isOverview = overview
        update()
        wake()
        if overview { UIAccessibility.post(notification: .screenChanged, argument: header) }
    }

    /// Backgrounds the app first, so it saves like on a real Home Screen, then stops it.
    private func close(_ tile: Tile) {
        guard let index = tiles.firstIndex(where: { $0 === tile }) else { return }
        keyboardTop = .infinity // its keyboard may leave without telling
        tiles.remove(at: index)
        if index < current || current == tiles.count { current = max(0, current - 1) }
        tile.scene.foreground = false
        tile.scene.onExit = nil
        tile.scene.onError = nil
        closing.insert(tile.app.id)
        haptic.impactOccurred()
        let lift = CGAffineTransform(translationX: 0, y: -60)
        UIView.animate(withDuration: 0.25) {
            tile.view.transform = tile.view.transform.concatenating(lift)
            [tile.view, tile.title, tile.close].forEach { $0.alpha = 0 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            tile.scene.terminate()
            tile.scene.controller.willMove(toParent: nil)
            tile.scene.controller.view.removeFromSuperview()
            tile.scene.controller.removeFromParent()
            [tile.view, tile.title, tile.close].forEach { $0.removeFromSuperview() }
            self.closing.remove(tile.app.id)
        }
        if tiles.isEmpty { goHome(); OpenAppsActivity.end() } else { update() }
    }

    private func step(_ by: Int) {
        let next = min(max(current + by, 0), tiles.count - 1)
        guard next != current else { return }
        current = next
        keyboardTop = .infinity
        haptic.impactOccurred()
        show(overview: false)
    }

    private func restart(_ tile: Tile) {
        close(tile)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.open(tile.app, withJIT: tile.withJIT) }
    }

    // MARK: State

    /// Shows the current state and tells each app whether it is on screen.
    private func update() {
        OpenAppsActivity.show(tiles.map(\.app), current: current)
        if isOverview { fillDock() }
        animate { self.arrange() }
        for (index, tile) in tiles.enumerated() {
            let foreground = isActive && isShown && !isOverview && index == current
            // iOS's own snapshot, because drawing an app from another process into an image comes out black.
            if isActive, tile.scene.foreground, !foreground, let picture = tile.scene.controller.view.snapshotView(afterScreenUpdates: false) {
                tile.snapshot?.removeFromSuperview()
                let framed = Picture(picture)
                framed.frame = tile.view.bounds
                framed.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                tile.view.insertSubview(framed, belowSubview: tile.cover)
                tile.snapshot = framed
            } else if foreground {
                // Gone once the app draws again, a moment later.
                let picture = tile.snapshot
                tile.snapshot = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { picture?.removeFromSuperview() }
            }
            tile.scene.foreground = foreground
        }
        turn()
    }

    private func turn() {
        setNeedsUpdateOfSupportedInterfaceOrientations()
        view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: supportedInterfaceOrientations))
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if let turning { return turning }
        guard isShown, !isOverview, tiles.indices.contains(current) else { return .portrait }
        return tiles[current].app.orientationMask
    }

    private func animate(_ changes: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: view, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction], animations: changes)
            return
        }
        UIView.animate(springDuration: 0.45, bounce: 0.12, initialSpringVelocity: 0, delay: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: changes)
    }

    // MARK: Views

    private func showWindow() {
        if window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = self
            window.windowLevel = .normal + 1
            self.window = window
            turned = scene.observe(\.effectiveGeometry) { [weak self] _, _ in MainActor.assumeIsolated { self?.view.setNeedsLayout() } }
        }
        view.alpha = 1
        window?.makeKeyAndVisible() // the keyboard only follows the key window
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.maximumContentSizeCategory = .accessibilityMedium
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.contentView.backgroundColor = accent.withAlphaComponent(0.18)
        backdrop.contentView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedOutside)))
        view.addSubview(backdrop)

        header.text = "Open apps"
        header.font = .preferredFont(forTextStyle: .title2).withTraits(.traitBold)
        header.adjustsFontForContentSizeCategory = true
        header.textColor = .white
        header.accessibilityTraits = .header
        empty.text = "No open apps"
        empty.font = .preferredFont(forTextStyle: .body)
        empty.adjustsFontForContentSizeCategory = true
        empty.textColor = .secondaryLabel
        empty.overrideUserInterfaceStyle = .dark

        closeAll.configuration?.title = "Close all"
        closeAll.configuration?.baseForegroundColor = .white
        closeAll.configuration?.buttonSize = .small
        closeAll.showsMenuAsPrimaryAction = true
        closeAll.menu = UIMenu(children: [UIAction(title: "Close all apps", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in
            Task { await self?.closeAll() }
        }])

        // A glowing circle, so it does not look like one more app.
        let home = UIButton(type: .system)
        home.setImage(UIImage(systemName: "house.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .bold)), for: .normal)
        home.tintColor = .white
        home.backgroundColor = accent
        home.layer.cornerRadius = 24
        home.layer.borderWidth = 2
        home.layer.borderColor = UIColor.white.cgColor
        home.layer.shadowColor = UIColor.white.cgColor
        home.layer.shadowOpacity = 0.8
        home.layer.shadowRadius = 7
        home.layer.shadowOffset = .zero
        home.accessibilityLabel = "XLauncher"
        home.addAction(UIAction { [weak self] _ in self?.goHome() }, for: .touchUpInside)
        dockRow.spacing = 14
        dockRow.alignment = .center
        dockRow.addArrangedSubview(home)
        [home.widthAnchor.constraint(equalToConstant: 48), home.heightAnchor.constraint(equalToConstant: 48)].forEach { $0.isActive = true }
        dockApps.showsHorizontalScrollIndicator = false
        dockApps.clipsToBounds = false // the glow reaches outside
        dockApps.addSubview(dockRow)
        dock.contentView.addSubview(dockApps)
        dock.clipsToBounds = true
        dock.layer.cornerCurve = .continuous

        bar.clipsToBounds = true
        bar.isUserInteractionEnabled = false
        barIcon.layer.cornerRadius = 5.5
        barIcon.layer.cornerCurve = .continuous
        barIcon.layer.borderWidth = 1 // dark icons stay visible on dark apps
        barIcon.layer.borderColor = UIColor(white: 1, alpha: 0.3).cgColor
        barIcon.layer.minificationFilter = .trilinear // sharp at this size
        barIcon.clipsToBounds = true
        barShadow.layer.shadowOpacity = 0.35
        barShadow.layer.shadowRadius = 3
        barShadow.layer.shadowOffset = CGSize(width: 0, height: 1)
        barShadow.isUserInteractionEnabled = false
        barShadow.addSubview(barIcon)
        pill.addSubview(barShadow)
        pill.addSubview(bar)
        pill.backgroundColor = UIColor(white: 0, alpha: 0.02)
        pill.isAccessibilityElement = true
        pill.accessibilityLabel = "Open apps"
        pill.accessibilityHint = "Shows all open apps."
        pill.addInteraction(UIContextMenuInteraction(delegate: self))
        pill.accessibilityTraits = .button
        pill.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Next app") { [weak self] _ in self?.step(1); return true },
            UIAccessibilityCustomAction(name: "Previous app") { [weak self] _ in self?.step(-1); return true },
        ]
        pill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedPill)))
        pill.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(swipePill)))
        edge.backgroundColor = UIColor(white: 0, alpha: 0.02) // like the tile covers
        edge.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(swipeEdge)))
        edge.isAccessibilityElement = true
        edge.accessibilityLabel = "Open apps"
        edge.accessibilityHint = "Shows all open apps."
        edge.accessibilityTraits = .button
        edge.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedEdge))) // only VoiceOver opens with it
        edgeBubble.frame = CGRect(x: 0, y: 0, width: 48, height: 48)
        edgeBubble.contentMode = .center
        edgeBubble.tintColor = .white
        edgeBubble.backgroundColor = accent
        edgeBubble.layer.cornerRadius = 24
        edgeBubble.alpha = 0
        [header, empty, closeAll, dock, pill, edge, edgeBubble].forEach(view.addSubview)

        let center = NotificationCenter.default
        center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.keyboardTop = frame.minY
                UIView.animate(withDuration: 0.25) { self.placePill() }
            }
        }
        // Apps must hear that they went to the background, or they do not save.
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isActive = false; self?.update(); OpenAppsActivity.leftScreen() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isActive = true; self?.update() }
        }
        // iOS can refuse a new Live Activity until XLauncher is fully in front.
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { OpenAppsActivity.show(self.tiles.map(\.app), current: self.current) } }
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in self.arrange() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != laidOutSize || edgeIsLeft != laidOutLeft else { return }
        laidOutSize = view.bounds.size
        laidOutLeft = edgeIsLeft
        arrange()
    }

    private func setUp(_ tile: Tile) {
        tile.view.bounds = view.bounds
        tile.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        tile.view.clipsToBounds = true
        tile.view.backgroundColor = .black
        tile.view.layer.cornerCurve = .continuous
        tile.view.alpha = 0
        tile.view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        view.insertSubview(tile.view, belowSubview: header)
        addChild(tile.scene.controller)
        tile.scene.controller.view.frame = tile.view.bounds
        tile.scene.controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tile.view.addSubview(tile.scene.controller.view)
        tile.scene.controller.didMove(toParent: self)

        // Takes the touches in the overview. Not quite see-through: iOS sends touches on an empty view
        // straight to the app below, because that runs in another process.
        tile.cover.frame = tile.view.bounds
        tile.cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tile.cover.backgroundColor = UIColor(white: 0, alpha: 0.02)
        tile.cover.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let lift = UIPanGestureRecognizer(target: self, action: #selector(dragTile))
        lift.delegate = self
        tile.cover.addGestureRecognizer(lift)
        tile.view.addSubview(tile.cover)
        tile.cover.isAccessibilityElement = true
        tile.cover.accessibilityLabel = tile.app.name
        tile.cover.accessibilityHint = "Opens the app. Swipe up to close it."
        tile.cover.accessibilityTraits = .button
        tile.cover.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Close") { [weak self, weak tile] _ in
            if let tile { self?.close(tile) }
            return true
        }]
        tile.cover.addInteraction(UIContextMenuInteraction(delegate: self))

        let icon = UIImageView(image: tile.icon)
        icon.layer.cornerRadius = 5
        icon.clipsToBounds = true
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let name = UILabel()
        name.text = tile.app.name
        name.font = .preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
        name.adjustsFontForContentSizeCategory = true
        name.textColor = .white
        tile.title.spacing = 8
        tile.title.alignment = .center
        [icon, name].forEach(tile.title.addArrangedSubview)
        tile.title.isAccessibilityElement = false
        tile.title.accessibilityElementsHidden = true
        tile.close.configuration?.image = UIImage(systemName: "xmark.circle.fill")
        tile.close.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(paletteColors: [.white, UIColor(white: 1, alpha: 0.25)])
        tile.close.accessibilityLabel = "Close \(tile.app.name)"
        tile.close.addAction(UIAction { [weak self, weak tile] _ in if let tile { self?.close(tile) } }, for: .touchUpInside)
        [tile.title, tile.close].forEach { $0.alpha = 0; view.insertSubview($0, belowSubview: header) }
    }

    /// Where every tile goes in the overview: a grid with gaps, as large as fits, centered.
    private func grid() -> (scale: CGFloat, centers: [CGPoint], titleHeight: CGFloat) {
        let size = view.bounds.size, safe = view.safeAreaInsets
        let top = safe.top + 20 + header.font.lineHeight + 20, bottom = safe.bottom + 20 + dockHeight + 16
        let area = CGRect(x: safe.left + 20, y: top, width: size.width - safe.left - safe.right - 40, height: size.height - top - bottom)
        let gap: CGFloat = 16, titleHeight = max(30, UIFont.preferredFont(forTextStyle: .subheadline).lineHeight + 10)
        let count = max(1, tiles.count)
        func scale(_ columns: Int) -> CGFloat {
            let rows = CGFloat((count + columns - 1) / columns), columns = CGFloat(columns)
            return min((area.width - gap * (columns - 1)) / columns / size.width,
                       (area.height - gap * (rows - 1) - titleHeight * rows) / rows / size.height)
        }
        let columns = (1...count).max { scale($0) < scale($1) } ?? 1
        let fitted = max(0.05, min(scale(columns), 0.6))
        let width = size.width * fitted, height = size.height * fitted
        let rows = (count + columns - 1) / columns
        let gridHeight = CGFloat(rows) * (titleHeight + height) + CGFloat(rows - 1) * gap
        let centers = tiles.indices.map { index in
            let row = index / columns, inRow = min(columns, tiles.count - row * columns)
            let rowWidth = CGFloat(inRow) * width + CGFloat(inRow - 1) * gap
            return CGPoint(x: area.midX - rowWidth / 2 + CGFloat(index % columns) * (width + gap) + width / 2,
                           y: area.midY - gridHeight / 2 + CGFloat(row) * (titleHeight + height + gap) + titleHeight + height / 2)
        }
        return (fitted, centers, titleHeight)
    }

    private let dockHeight: CGFloat = 72

    private func arrange() {
        let safe = view.safeAreaInsets, width = view.bounds.width
        backdrop.alpha = isOverview ? 1 : 0
        header.alpha = isOverview && !tiles.isEmpty ? 1 : 0
        empty.alpha = isOverview && tiles.isEmpty ? 1 : 0
        closeAll.alpha = isOverview && !tiles.isEmpty ? 1 : 0
        dock.alpha = isOverview ? 1 : 0
        let inApp = isShown && !isOverview && !tiles.isEmpty
        pill.alpha = inApp && !Self.usesSwipe ? 1 : 0
        edge.isHidden = !inApp || !Self.usesSwipe
        edge.frame = CGRect(x: edgeIsLeft ? 0 : width - 16, y: 0, width: 16, height: view.bounds.height)
        header.frame = CGRect(x: safe.left + 20, y: safe.top + 20, width: width - safe.left - safe.right - 40, height: header.font.lineHeight)
        closeAll.frame.size = closeAll.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        closeAll.center = CGPoint(x: width - safe.right - 20 - closeAll.frame.width / 2, y: header.center.y)
        empty.sizeToFit()
        empty.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        dockRow.frame.size = dockRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let dockWidth = min(dockRow.frame.width + 24, width - safe.left - safe.right - 40)
        dock.frame = CGRect(x: view.bounds.midX - dockWidth / 2, y: view.bounds.height - max(safe.bottom, 12) - 12 - dockHeight, width: dockWidth, height: dockHeight)
        dock.layer.cornerRadius = 26
        dockApps.frame = dock.bounds.insetBy(dx: 12, dy: 0)
        dockRow.frame.origin = CGPoint(x: 0, y: (dockHeight - dockRow.frame.height) / 2)
        dockApps.contentSize = CGSize(width: dockRow.frame.width, height: dockHeight)
        placePill()

        let (scale, centers, titleHeight) = grid()
        for (index, tile) in tiles.enumerated() {
            let active = index == current
            tile.cover.isHidden = !isOverview
            tile.scene.controller.view.isUserInteractionEnabled = !isOverview && active
            tile.scene.controller.view.accessibilityElementsHidden = isOverview || !active
            tile.cover.accessibilityValue = active ? "Current app" : nil
            tile.view.bounds = view.bounds
            tile.view.alpha = 1
            if isOverview {
                tile.view.center = centers[index]
                tile.view.transform = CGAffineTransform(scaleX: scale, y: scale)
                tile.view.layer.cornerRadius = 14 / scale
                tile.view.layer.borderWidth = (active ? 3 : 1) / scale
                tile.view.layer.borderColor = (active ? accent : UIColor(white: 1, alpha: 0.2)).cgColor
                let tileWidth = width * scale, top = centers[index].y - view.bounds.height * scale / 2 - titleHeight
                tile.title.frame = CGRect(x: centers[index].x - tileWidth / 2 + 2, y: top, width: tileWidth - 40, height: titleHeight - 4)
                tile.close.frame = CGRect(x: centers[index].x + tileWidth / 2 - 38, y: top + (titleHeight - 4) / 2 - 22, width: 44, height: 44)
                tile.title.alpha = 1
                tile.close.alpha = 1
            } else {
                // Side by side like workspaces, so a swipe slides the next one in.
                tile.view.center = CGPoint(x: view.bounds.midX + CGFloat(index - current) * (width + 24) + swipe, y: view.bounds.midY)
                tile.view.transform = .identity
                tile.view.layer.cornerRadius = swipe == 0 ? 0 : 36
                tile.view.layer.borderWidth = 0
                tile.title.alpha = 0
                tile.close.alpha = 0
            }
        }
    }

    // MARK: Bar and dock

    /// Below the Dynamic Island or the notch; phones with a Home button have a status bar of 20 points.
    private var usesIcon: Bool {
        let fullScreen = tiles.indices.contains(current) && tiles[current].app.hidesStatusBar
        return view.safeAreaInsets.top >= 44 && view.bounds.height > view.bounds.width && !fullScreen
    }

    /// In portrait on phones with a Dynamic Island or notch: the app's icon just below its middle, so it never covers
    /// what iOS shows in or beside the island, however wide that grows. Elsewhere: a bar with one dot per open app,
    /// just above the home indicator and the keyboard.
    private func placePill() {
        while dots.count < tiles.count {
            let dot = UIView()
            dot.layer.cornerRadius = 3
            bar.contentView.addSubview(dot)
            dots.append(dot)
        }
        while dots.count > tiles.count { dots.removeLast().removeFromSuperview() }
        var x: CGFloat = 8
        for (index, dot) in dots.enumerated() {
            let dotWidth: CGFloat = index == current ? 22 : 6
            dot.frame = CGRect(x: x, y: 4, width: dotWidth, height: 6)
            dot.backgroundColor = index == current ? .white : UIColor(white: 1, alpha: 0.45)
            x += dotWidth + 6
        }
        let safe = view.safeAreaInsets, asIcon = usesIcon
        bar.isHidden = asIcon
        barShadow.isHidden = !asIcon
        if tiles.indices.contains(current) { barIcon.image = tiles[current].icon }
        if asIcon {
            // The safe area starts 11 points below the island and about 14 below a notch.
            pill.frame = CGRect(x: view.bounds.midX - 50, y: safe.top - 11, width: 100, height: 36)
            barShadow.frame = CGRect(x: 39, y: 3, width: 22, height: 22) // ends above the title in a navigation bar
            barIcon.frame = barShadow.bounds
        } else {
            let y = min(view.bounds.height - max(safe.bottom, 28) + 6, keyboardTop - 14)
            bar.frame.size = CGSize(width: x + 2, height: 14)
            bar.layer.cornerRadius = 7
            pill.frame = CGRect(x: view.bounds.midX - (bar.frame.width + 100) / 2, y: y - 22, width: bar.frame.width + 100, height: 44)
            bar.center = CGPoint(x: pill.bounds.midX, y: pill.bounds.midY)
        }
        pill.accessibilityValue = tiles.indices.contains(current) ? "\(tiles[current].app.name), \(current + 1) of \(tiles.count)" : nil
    }

    /// The bar is bright for a moment after each use, then faint, so it does not distract from the app. The icon stays.
    private func wake() {
        dimming?.cancel()
        bar.alpha = 1
        let dim = DispatchWorkItem { [weak self] in UIView.animate(withDuration: 0.6) { self?.bar.alpha = 0.4 } }
        dimming = dim
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: dim)
    }

    /// The open apps, next to the way home.
    private func fillDock() {
        dockRow.arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        for tile in tiles {
            let button = UIButton(type: .custom)
            button.setImage(tile.icon ?? UIImage(systemName: "app.fill"), for: .normal)
            button.contentHorizontalAlignment = .fill
            button.contentVerticalAlignment = .fill
            button.layer.cornerRadius = 11
            button.layer.cornerCurve = .continuous
            button.clipsToBounds = true
            button.accessibilityLabel = "Open \(tile.app.name)"
            button.addAction(UIAction { [weak self] _ in self?.open(tile.app) }, for: .touchUpInside)
            [button.widthAnchor.constraint(equalToConstant: 48), button.heightAnchor.constraint(equalToConstant: 48)].forEach { $0.isActive = true }
            dockRow.addArrangedSubview(button)
        }
    }

    @objc private func tappedPill() {
        haptic.impactOccurred()
        showOverview()
    }

    /// Sideways follows the finger to the next app; away from the edge (down from the island) opens the overview.
    @objc private func swipePill(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: view), speed = pan.velocity(in: view)
        wake()
        if pan.state == .began { swipesSideways = nil } // its distance and speed are often still zero
        // A quick flick can end without ever reporting a change.
        else if swipesSideways == nil, max(abs(move.x), abs(move.y)) > 4 { swipesSideways = abs(move.x) > abs(move.y) }
        switch pan.state {
        case .changed:
            guard swipesSideways == true else { return }
            let atEnd = (current == 0 && move.x > 0) || (current == tiles.count - 1 && move.x < 0)
            swipe = atEnd ? move.x / 4 : move.x
            arrange()
        case .ended where swipesSideways == true, .cancelled, .failed:
            let fling = abs(speed.x) > 300 ? speed.x : move.x
            let next = pan.state == .ended && (abs(move.x) > view.bounds.width / 5 || abs(speed.x) > 300) ? current + (fling < 0 ? 1 : -1) : current
            swipe = 0
            if next != current, tiles.indices.contains(next) { step(next - current) } else { animate { self.arrange() } }
        case .ended:
            let pull: CGFloat = usesIcon ? 1 : -1
            if move.y * pull > 20 || speed.y * pull > 300 { tappedPill() }
        default: break
        }
    }

    @objc private func tappedEdge() {
        if UIAccessibility.isVoiceOverRunning { tappedPill() }
    }

    /// Like Android's gesture: a bubble follows the finger, and letting go far enough in opens the overview.
    @objc private func swipeEdge(_ pan: UIPanGestureRecognizer) {
        let inward: CGFloat = edgeIsLeft ? 1 : -1
        let pull = min(max(pan.translation(in: view).x * inward, 0), 90), isFar = pull > 45
        switch pan.state {
        case .changed:
            if isFar, edgeBubble.alpha < 1 { haptic.impactOccurred() }
            edgeBubble.alpha = isFar ? 1 : pull / 90
            edgeBubble.center = CGPoint(x: edgeIsLeft ? pull - 24 : view.bounds.width + 24 - pull, y: pan.location(in: view).y)
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.2) { self.edgeBubble.alpha = 0 }
            if pan.state == .ended, isFar || pan.velocity(in: view).x * inward > 400 { showOverview() }
        default: break
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        if interaction.view === pill, tiles.indices.contains(current) {
            let tile = tiles[current]
            return UIContextMenuConfiguration(actionProvider: { [weak self, weak tile] _ in
                guard let self, let tile else { return nil }
                return UIMenu(children: [
                    UIAction(title: "XLauncher", image: UIImage(systemName: "house.fill")) { _ in self.goHome() },
                    UIAction(title: "Close \(tile.app.name)", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in self.close(tile) },
                ])
            })
        }
        guard isOverview, let tile = tiles.first(where: { $0.cover === interaction.view }) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self, weak tile] _ in
            guard let self, let tile else { return nil }
            return UIMenu(children: [
                UIAction(title: "Restart", image: UIImage(systemName: "arrow.clockwise")) { _ in self.restart(tile) },
                UIAction(title: "Close", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in self.close(tile) },
            ])
        })
    }

    // The whole tile lifts, not the nearly clear cover that takes the touch.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        let parameters = UIPreviewParameters()
        if interaction.view === pill {
            let shown = usesIcon ? barIcon : bar
            parameters.visiblePath = UIBezierPath(roundedRect: shown.bounds, cornerRadius: shown.layer.cornerRadius)
            return UITargetedPreview(view: shown, parameters: parameters)
        }
        guard let tile = tiles.first(where: { $0.cover === interaction.view }) else { return nil }
        parameters.visiblePath = UIBezierPath(roundedRect: tile.view.bounds, cornerRadius: tile.view.layer.cornerRadius)
        return UITargetedPreview(view: tile.view, parameters: parameters)
    }

    // MARK: Overview gestures

    @objc private func tappedOutside() {
        if tiles.isEmpty { goHome() } else { show(overview: false) }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard isOverview, let index = tiles.firstIndex(where: { $0.cover === tap.view }) else { return }
        current = index
        show(overview: false)
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: view)
        return isOverview && speed.y < 0 && abs(speed.y) > abs(speed.x)
    }

    /// Swipe a tile up to close it.
    @objc private func dragTile(_ pan: UIPanGestureRecognizer) {
        guard let tile = tiles.first(where: { $0.cover === pan.view }) else { return }
        let lift = min(0, pan.translation(in: view).y)
        switch pan.state {
        case .changed:
            let (scale, _, _) = grid()
            tile.view.transform = CGAffineTransform(translationX: 0, y: lift).scaledBy(x: scale, y: scale)
            [tile.title, tile.close].forEach { $0.transform = CGAffineTransform(translationX: 0, y: lift) }
            tile.view.alpha = 1 + lift / view.bounds.height
        default:
            [tile.title, tile.close].forEach { $0.transform = .identity }
            if pan.state == .ended, lift < -80 || pan.velocity(in: view).y < -800 { close(tile) } else { animate { self.arrange() } }
        }
    }
}

private extension IPAApp {
    var orientationMask: UIInterfaceOrientationMask {
        let mask = orientations.reduce(into: UIInterfaceOrientationMask()) { mask, name in
            switch name {
            case "UIInterfaceOrientationPortrait": mask.insert(.portrait)
            case "UIInterfaceOrientationLandscapeLeft": mask.insert(.landscapeLeft)
            case "UIInterfaceOrientationLandscapeRight": mask.insert(.landscapeRight)
            default: break // upside down: iPhones with Face ID do not have it
            }
        }
        return mask.isEmpty ? .portrait : mask
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? self
    }
}

/// An app's picture in its own shape, such as a sideways game on an upright card.
private final class Picture: UIView {
    private let picture: UIView
    private let size: CGSize

    init(_ picture: UIView) {
        self.picture = picture
        size = picture.bounds.size
        super.init(frame: .zero)
        backgroundColor = .black
        addSubview(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        picture.bounds.size = CGSize(width: size.width * scale, height: size.height * scale)
        picture.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}
