import Foundation

/// Entry point in the helper process. LiveProcess loads this library and calls it with the host's request.
@_cdecl("XLDebuggerMain")
public func debuggerMain(_ argc: Int32, _ argv: UnsafeRawPointer?, _ envp: UnsafeRawPointer?, _ apple: UnsafeRawPointer?) -> Int32 {
    guard let handler = NSClassFromString("LiveProcessHandler") as? NSObject.Type,
          let request = handler.perform(NSSelectorFromString("retrievedAppInfo"))?.takeUnretainedValue() as? [String: Any],
          let endpoint = request["endpoint"] as? NSXPCListenerEndpoint else { exit(1) }
    let connection = NSXPCConnection(listenerEndpoint: endpoint)
    connection.remoteObjectInterface = NSXPCInterface(with: XLHelperHost.self)
    connection.activate()
    // Synchronous, so the last message is delivered before this process ends.
    guard let host = connection.synchronousRemoteObjectProxyWithErrorHandler({ _ in }) as? XLHelperHost else { exit(1) }

    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        do {
            try run(request) { host.progress($0) }
            host.finishedWithError(nil)
        } catch {
            host.finishedWithError(error.localizedDescription)
        }
        done.signal()
    }
    thread.stackSize = 8 << 20
    thread.start()
    while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1)) }
    exit(0) // iOS treats returning from here as a crash
}

private struct HelperError: LocalizedError {
    let errorDescription: String?
}

private func run(_ request: [String: Any], progress: @escaping (String) -> Void) throws {
    // For the switcher: LiveContainer runs signed apps here only if this process knows a certificate password.
    // It never uses it, and the apps are already signed, so the real one stays in XLauncher.
    if request["mode"] as? String == "allow-signed" {
        let group = (NSClassFromString("LCSharedUtils") as? NSObject.Type)?.perform(NSSelectorFromString("appGroupID"))?.takeUnretainedValue() as? String
        (UserDefaults(suiteName: group) ?? .standard).set("marker", forKey: "LCCertificatePassword")
        return
    }
    guard let pairing = request["pairing"] as? Data else { throw HelperError(errorDescription: "The pairing file is missing.") }
    let pairingFile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try pairing.write(to: pairingFile, options: .completeFileProtectionUnlessOpen)
    defer { try? FileManager.default.removeItem(at: pairingFile) }
    let paths = DDIPaths.default(in: URL.libraryDirectory.appending(path: "XLauncher"))

    switch request["mode"] as? String {
    case "battery":
        progress(try DDISession(pairingFilePath: pairingFile.path, configuration: StikJIT.Configuration().resolved()).battery())
    case "prepare":
        switch StikJIT.prepareDevice(pairingFile: pairingFile, paths: paths, progress: { progress(describe($0)) }) {
        case .ready: return
        case .unreachable(let reason): throw HelperError(errorDescription: "The loopback VPN is off or not working: \(reason)")
        case .preparationFailed(let reason): throw HelperError(errorDescription: reason)
        }
    case "jit":
        guard let pid = request["pid"] as? Int32, let script = request["script"] as? String else { throw HelperError(errorDescription: "Invalid request.") }
        try StikJIT.enableJIT(targetPID: pid, pairingFile: pairingFile, ddiPaths: paths, script: .customBase64(script),
                              preparationProgress: { progress(describe($0)) }, progress: progress)
    default:
        throw HelperError(errorDescription: "Unknown request.")
    }
}

private func describe(_ stage: StikJIT.PreparationStage) -> String {
    switch stage {
    case .checkingReachability: "Checking the loopback VPN"
    case .checkingDDI: "Checking Apple's developer image"
    case .downloadingDDI(let fraction, _): "Downloading Apple's developer image: \(Int(fraction * 100))%"
    case .mountingDDI: "Loading Apple's developer image"
    case .verifyingDDI: "Verifying"
    case .ready: "Ready"
    }
}
