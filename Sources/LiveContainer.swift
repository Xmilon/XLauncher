import Foundation
import ObjectiveC

/// The bridge to the LiveContainer code this app is built on. See also Engine/Engine.h.
enum LiveContainer {
    private static let interfaceKey = "XLShowLiveContainer"

    /// Restarts the process into an app. False when LiveContainer's code is missing.
    @discardableResult
    static func launch(_ bundle: String) -> Bool {
        let selector = NSSelectorFromString("launchToGuestAppWithURL:")
        guard let utils = NSClassFromString("LCSharedUtils"), let method = class_getClassMethod(utils, selector) else { return false }
        typealias Launch = @convention(c) (AnyClass, Selector, NSURL) -> ObjCBool
        return unsafeBitCast(method_getImplementation(method), to: Launch.self)(utils, selector, AppLink.url(opening: bundle) as NSURL).boolValue
    }

    /// Restarts into LiveContainer's own interface, for anything XLauncher has no screen for.
    static func showInterface() -> Bool {
        UserDefaults.standard.set(true, forKey: interfaceKey)
        return launch("ui")
    }

    static func takeInterfaceRequest() -> Bool { take(interfaceKey) as? Bool ?? false }

    /// Why the last IPA app did not start.
    static func takeError() -> String? { take("error") as? String }

    static func interfaceMain() -> (@convention(c) () -> Int32)? {
        guard let library = dlopen("@executable_path/Frameworks/LCInterface.framework/LiveContainerSwiftUI", RTLD_LAZY),
              let main = dlsym(library, "main") else { return nil }
        return unsafeBitCast(main, to: (@convention(c) () -> Int32).self)
    }

    static func addBackButton() {
        dlopen("@executable_path/Frameworks/XLGuest.dylib", RTLD_LAZY)
    }

    /// Whether iOS accepts the app's signature. It stops being valid when the certificate changes.
    static func isSigned(_ executable: URL) -> Bool {
        guard let check = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "checkCodeSignature") else { return false } // -2: RTLD_DEFAULT
        return unsafeBitCast(check, to: (@convention(c) (UnsafePointer<CChar>) -> Bool).self)(executable.path)
    }

    static func sign(_ bundle: URL, isNew: Bool) async throws {
        let error: String? = await withCheckedContinuation { continuation in
            XLSignApp(bundle.path, isNew) { @Sendable in continuation.resume(returning: $0) }
        }
        if let error { throw InstallError("Could not sign the app: \(error)") }
    }

    static func unpack(_ archive: URL, to folder: URL) async throws {
        let code = await Task.detached { XLExtract(archive.path, folder.path, Progress(totalUnitCount: 100)) }.value
        if code != 0 { throw InstallError("Could not unpack this file.") }
    }

    static let installer = IPAInstaller(unpack: { try await unpack($0, to: $1) }, sign: { try await sign($0, isNew: $1) })

    static let tweaks = Tweaks(unpack: { try await unpack($0, to: $1) }, sign: { library in
        if let error = XLSignLibrary(library.path) { throw InstallError("Could not sign the tweak: \(error)") }
    })

    private static func take(_ key: String) -> Any? {
        defer { UserDefaults.standard.removeObject(forKey: key) }
        return UserDefaults.standard.object(forKey: key)
    }
}
