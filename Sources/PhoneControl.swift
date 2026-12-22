import AVFAudio
import UIKit

/// Lets an agent on this iPhone, such as Claude Code in a Linux app, see and use the whole iPhone without a computer:
/// a tool server on 127.0.0.1 that talks to iOS's developer services through the loopback VPN, as JIT does.
/// The work is in XLControl.dylib (Control/, tools/control/src/ios.rs).
@MainActor @Observable final class PhoneControl {
    static let shared = PhoneControl()
    nonisolated static let port: UInt16 = 7311

    struct Action: Identifiable { let id = UUID(); let date = Date.now; let text: String }

    private(set) var isOn = false
    /// What turning on does right now.
    private(set) var step: String?
    private(set) var problem: String?
    /// The latest first.
    private(set) var actions: [Action] = []
    private var silence: AVAudioPlayer?
    private var interruption: Any?
    private var reasonsToStay = 0

    /// Every app on the iPhone can reach 127.0.0.1, so only one that knows this gets in.
    private(set) var token = Keychain.value("control-token", as: String.self) ?? ""

    var setupCommand: String {
        "claude mcp add --transport http iphone http://127.0.0.1:\(Self.port)/mcp --header \"Authorization: Bearer \(token)\""
    }

    func turnOn() async {
        guard !isOn, step == nil else { return }
        problem = nil
        step = "Checking the connection"
        defer { step = nil }
        do {
            if token.isEmpty { try newToken() }
            try await JIT.prepare { text in Task { @MainActor in if self.step != nil { self.step = text } } }
            typealias Serve = @Sendable @convention(c) (UInt16, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, @convention(c) (UnsafePointer<CChar>) -> Void) -> UnsafeMutablePointer<CChar>?
            let serve = try Self.function("xl_serve", as: Serve.self)
            let (token, app) = (token, Bundle.main.bundleIdentifier ?? "")
            try stayAwake()
            isOn = true
            Thread.detachNewThread {
                let error = serve(Self.port, token, JIT.pairingFile.path, app) { text in
                    let text = String(cString: text)
                    Task { @MainActor in PhoneControl.shared.note(text) }
                }
                let reason = error.map { String(cString: $0) }
                free(error)
                Task { @MainActor in PhoneControl.shared.ended(reason) }
            }
        } catch { problem = error.localizedDescription }
    }

    func turnOff() {
        typealias Stop = @convention(c) () -> Void
        try? Self.function("xl_stop", as: Stop.self)()
    }

    /// Whoever had the old one is out.
    func newToken() throws {
        let fresh = Data((0..<24).map { _ in UInt8.random(in: 0...255) }).base64EncodedString().filter { $0.isLetter || $0.isNumber }
        try Keychain.set("control-token", fresh)
        token = fresh
        turnOff()
    }

    /// Gives iOS a configuration profile without a web page. It then waits in the Settings app.
    static func install(profile: Data) async throws {
        try await JIT.prepare { _ in }
        typealias Install = @Sendable @convention(c) (UnsafePointer<CChar>, UnsafePointer<UInt8>, Int) -> UnsafeMutablePointer<CChar>?
        let install = try function("xl_install_profile", as: Install.self)
        let path = JIT.pairingFile.path
        try await finish { profile.withUnsafeBytes { install(path, $0.bindMemory(to: UInt8.self).baseAddress!, profile.count) } }
    }

    /// Taps through Settings to install that profile. Only the passcode is left to the owner. Throws when it got stuck on the way.
    func approve(profile name: String) async throws {
        typealias Approve = @Sendable @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
        let approve = try Self.function("xl_approve_profile", as: Approve.self)
        let path = JIT.pairingFile.path
        try stayAwake()
        defer { mayRest() }
        try await Self.finish { approve(path, name) }
    }

    private static func finish(_ work: @escaping @Sendable () -> UnsafeMutablePointer<CChar>?) async throws {
        try await Task.detached {
            if let error = work() { defer { free(error) }; throw InstallError(String(cString: error)) }
        }.value
    }

    private static func function<T>(_ name: String, as type: T.Type) throws -> T {
        guard let library = dlopen(Bundle.main.bundleURL.appending(path: "Frameworks/XLControl.dylib").path, RTLD_NOW), let symbol = dlsym(library, name) else {
            throw InstallError("The phone control is missing from this build.")
        }
        return unsafeBitCast(symbol, to: type)
    }

    private func note(_ text: String) {
        actions.insert(Action(text: text), at: 0)
        if actions.count > 50 { actions.removeLast() }
    }

    private func ended(_ reason: String?) {
        isOn = false
        problem = reason
        mayRest()
    }

    /// iOS pauses XLauncher as soon as the agent opens another app, unless XLauncher plays something: silence, mixed with other sound.
    private func stayAwake() throws {
        defer { if silence != nil { reasonsToStay += 1 } } // not when it throws
        guard silence == nil else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, options: .mixWithOthers)
        try session.setActive(true)
        let player = try AVAudioPlayer(data: Self.silentSound)
        player.numberOfLoops = -1
        player.play()
        silence = player
        // A phone call stops it.
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                try? AVAudioSession.sharedInstance().setActive(true)
                _ = PhoneControl.shared.silence?.play()
            }
        }
    }

    private func mayRest() {
        reasonsToStay -= 1
        guard reasonsToStay == 0 else { return }
        silence?.stop()
        silence = nil
        interruption.map(NotificationCenter.default.removeObserver)
        interruption = nil
    }

    /// One second of nothing as a WAV file: 8000 samples of 16 bits.
    private static let silentSound: Data = {
        func number<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let size: UInt32 = 16000
        var wav = Data("RIFF".utf8) + number(36 + size) + Data("WAVEfmt ".utf8) + number(UInt32(16)) + number(UInt16(1)) + number(UInt16(1))
        wav += number(UInt32(8000)) + number(size) + number(UInt16(2)) + number(UInt16(16)) + Data("data".utf8) + number(size)
        return wav + Data(count: Int(size))
    }()
}
