import SwiftUI

struct XLauncherApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    init() { InstallSignal.start() }

    var body: some Scene {
        WindowGroup { LauncherView() }
    }
}

/// LiveContainer's startup code loads this library instead of its own interface and calls main.
@_cdecl("main") public func xlauncherMain() -> Int32 {
    if LiveContainer.takeInterfaceRequest(), let interface = LiveContainer.interfaceMain() {
        LiveContainer.addBackButton()
        return interface()
    }
    MainActor.assumeIsolated { XLauncherApp.main() }
    return 0
}
