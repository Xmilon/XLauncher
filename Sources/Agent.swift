import CryptoKit
import LocalAuthentication
import SwiftUI
import UserNotifications

/// Requests from agents on the paired PC, such as Claude Code: a notification, a page to answer on, and a signed answer.
/// tools/agent puts a folder with request.json here over the cable and wakes XLauncher in the background, so it needs no
/// push service and opens no card. The answer goes into the same folder.
@MainActor @Observable final class Agent {
    static let shared = Agent()
    nonisolated static let notificationKey = "XLauncherAgent"
    private static let folder = sharedFolder.appending(path: "agent")
    static var icon: UIImage? { UIImage(contentsOfFile: folder.appending(path: "icon.png").path) }

    struct Request: Codable, Identifiable {
        struct Option: Codable { var label: String; var description: String?; var preview: String? }
        struct Question: Codable { var question: String; var header: String?; var options: [Option]; var multiSelect: Bool? }
        enum Kind: String, Codable { case permission, questions, notice }
        var id: String, nonce: String, expires: Double, kind: Kind
        var agent: String, place: String?, title: String, text: String?, detail: String?
        var images: [String]?, questions: [Question]?
        var isExpired: Bool { expires < Date.now.timeIntervalSince1970 }
    }

    /// What is signed. `request` is the hash of the exact request that was on the screen, so an answer fits no other one.
    private struct Answer: Encodable {
        enum Behavior: String, Encodable { case allow, deny, answered }
        var id: String, nonce: String, request: String, behavior: Behavior, answers: [String: String], message: String?, at: Double
    }

    /// Two keys in the Secure Enclave: iOS itself asks for Face ID before every use of `approvals`, and the PC accepts nothing
    /// else for a permission. So whatever else can tap on the screen cannot approve anything.
    private struct Keys: Codable { var answers: Data, approvals: Data }

    private(set) var requests: [Request] = []
    private(set) var code: String?
    var problem: String?
    private var watch: DispatchSourceFileSystemObject?
    private var window: UIWindow?
    /// Where the page opens: the request of the notification that was tapped.
    var path: [String] = []

    var isOn: Bool { code != nil }

    func start() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let keys = Keychain.value("agent-keys", as: Keys.self) { try? publish(keys) }
        refresh()
        let descriptor = open(Self.folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { Agent.shared.refresh() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watch = source
    }

    // MARK: Pairing

    func turnOn() async {
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                throw InstallError("Allow notifications for XLauncher in the iPhone's Settings first.")
            }
            guard SecureEnclave.isAvailable, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil) else {
                throw InstallError("This iPhone cannot keep the keys safe.")
            }
            let keys = Keys(answers: try SecureEnclave.P256.Signing.PrivateKey().dataRepresentation,
                            approvals: try SecureEnclave.P256.Signing.PrivateKey(accessControl: access).dataRepresentation)
            try Keychain.set("agent-keys", keys)
            try publish(keys)
            refresh()
        } catch { problem = error.localizedDescription }
    }

    func turnOff() {
        try? Keychain.set("agent-keys", Keys?.none)
        code = nil
        try? FileManager.default.removeItem(at: Self.folder.appending(path: "device.json"))
        requests.forEach { dismiss($0) }
    }

    /// Only the public halves. The code is their hash: the same one on the PC means nobody swapped them on the way.
    private func publish(_ keys: Keys) throws {
        let answers = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: keys.answers).publicKey.pemRepresentation
        let approvals = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: keys.approvals).publicKey.pemRepresentation
        let device = ["name": UIDevice.current.name, "answers": answers, "approvals": approvals]
        try JSONEncoder().encode(device).write(to: Self.folder.appending(path: "device.json"), options: .atomic)
        let number = SHA256.hash(data: Data((answers + approvals).utf8)).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 100_000_000
        let digits = String(format: "%08llu", number)
        code = digits.prefix(4) + " " + digits.suffix(4)
    }

    // MARK: Requests

    private func refresh() {
        guard isOn else { return }
        let files = FileManager.default
        var found: [Request] = []
        for place in (try? files.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: place.appending(path: "request.json")), let request = try? JSONDecoder().decode(Request.self, from: data),
                  request.id == place.lastPathComponent, !files.fileExists(atPath: place.appending(path: "answer.json").path) else { continue }
            if request.isExpired { try? files.removeItem(at: place); continue }
            found.append(request)
            let seen = place.appending(path: "seen")
            if !files.fileExists(atPath: seen.path) {
                files.createFile(atPath: seen.path, contents: nil)
                notify(request)
            }
        }
        // Answered on the PC, or taken back.
        let gone = requests.map(\.id).filter { id in !found.contains { $0.id == id } }
        path.removeAll { gone.contains($0) }
        requests = found.sorted { $0.expires > $1.expires }
        let center = UNUserNotificationCenter.current(), open = Set(found.map(\.id))
        center.getDeliveredNotifications { delivered in
            let old = delivered.filter { ($0.request.content.userInfo[Self.notificationKey] as? String).map { !open.contains($0) } ?? false }.map(\.request.identifier)
            if !old.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: old) }
        }
    }

    private func notify(_ request: Request) {
        let content = UNMutableNotificationContent()
        content.title = request.agent + (request.kind == .permission ? " needs your OK" : request.kind == .questions ? " has a question" : "")
        content.subtitle = request.place ?? ""
        content.body = request.kind == .questions ? request.questions?.first?.question ?? request.title : [request.title, request.text ?? request.detail].compactMap(\.self).joined(separator: "\n")
        content.sound = .default
        content.threadIdentifier = Self.notificationKey
        content.userInfo = [Self.notificationKey: request.id]
        // iOS moves the attached file away, so give it a copy.
        let source = request.images?.first.map { file($0, of: request) } ?? Self.folder.appending(path: "icon.png")
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + source.pathExtension)
        if (try? FileManager.default.copyItem(at: source, to: copy)) != nil, let picture = try? UNNotificationAttachment(identifier: "picture", url: copy) { content.attachments = [picture] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: request.id, content: content, trigger: nil))
    }

    /// The name comes from the PC, so keep it inside the request's folder.
    func file(_ name: String, of request: Request) -> URL {
        Self.folder.appending(path: request.id).appending(path: (name as NSString).lastPathComponent)
    }

    func dismiss(_ request: Request) {
        try? FileManager.default.removeItem(at: Self.folder.appending(path: request.id))
        refresh()
    }

    // MARK: Answers

    func allow(_ request: Request) async { await answer(request, .allow) }
    func deny(_ request: Request, message: String) async { await answer(request, .deny, message: message) }
    func answer(_ request: Request, with answers: [String: String]) async { await answer(request, .answered, answers: answers) }

    private func answer(_ request: Request, _ behavior: Answer.Behavior, answers: [String: String] = [:], message: String = "") async {
        let place = Self.folder.appending(path: request.id)
        do {
            guard !request.isExpired else { throw InstallError("Too late: the PC no longer waits for this answer.") }
            guard let keys = Keychain.value("agent-keys", as: Keys.self) else { throw InstallError("Agent is off.") }
            guard let shown = try? Data(contentsOf: place.appending(path: "request.json")), let same = try? JSONDecoder().decode(Request.self, from: shown), same.nonce == request.nonce else {
                throw InstallError("This was already answered on the PC.")
            }
            let hash = SHA256.hash(data: shown).map { String(format: "%02x", $0) }.joined()
            let payload = try JSONEncoder().encode(Answer(id: request.id, nonce: request.nonce, request: hash, behavior: behavior, answers: answers,
                                                          message: message.isEmpty ? nil : message, at: Date.now.timeIntervalSince1970))
            let key = behavior == .allow ? keys.approvals : keys.answers
            let title = "Allow: \(request.title)"
            // Signing waits for Face ID.
            let signature = try await Task.detached {
                let context = LAContext()
                context.localizedReason = title
                return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: key, authenticationContext: context).signature(for: payload).derRepresentation
            }.value
            guard FileManager.default.fileExists(atPath: place.path) else { throw InstallError("This was already answered on the PC.") }
            try JSONEncoder().encode(["payload": payload.base64EncodedString(), "signature": signature.base64EncodedString()])
                .write(to: place.appending(path: "answer.json"), options: .atomic)
            refresh()
            if requests.isEmpty { hide() } // back to what was on the screen before the notification
        } catch let error as LAError where error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
        } catch { problem = error.localizedDescription; refresh() }
    }

    // MARK: Window

    /// Over whatever the window shows, also an app's card: so a tap on the notification opens no other card.
    func show(_ id: String? = nil) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState != .background && $0.session.role == .windowApplication }) else { return }
        refresh()
        path = id.flatMap { id in requests.contains { $0.id == id } ? [id] : nil } ?? []
        guard window == nil || window?.windowScene != scene else { return }
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 3 // the app's is 1, XLauncher's over an app 2 (Cards.cover)
        window.rootViewController = UIHostingController(rootView: AgentView())
        window.alpha = 0
        window.makeKeyAndVisible()
        UIView.animate(withDuration: 0.25) { window.alpha = 1 }
        self.window = window
    }

    func hide() {
        guard let window else { return }
        self.window = nil
        UIView.animate(withDuration: 0.2) { window.alpha = 0 } completion: { _ in
            window.isHidden = true
            window.windowScene?.windows.first { !$0.isHidden && $0 !== window }?.makeKey()
        }
    }
}
