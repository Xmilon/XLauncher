import CryptoKit
import Foundation

/// The machine data Apple wants with every sign-in request ("anisette"). An iPhone app cannot get it from iOS,
/// so a helper server computes it (anisette-v3, as SideStore and xtool use; ported from xtool's OmnisetteADIProvider,
/// MIT, Copyright (c) 2020 Kabir Oberai). The server sees this random machine identity and the iPhone's IP address,
/// never the Apple account or the password: those go straight to Apple.
enum Anisette {
    static let serverKey = "anisetteServer"
    /// These run the same software, and a machine set up on one works on all of them (checked 2026-12-28: same machine ID back).
    /// Each is down now and then, so the next one is asked. mac-ani.jkcoxson.com refuses their machines (-45061).
    static let servers = ["https://ani.iloader.app", "https://ani.sidestore.io", "https://ani.sidestore.app", "https://ani.sidestore.zip",
                          "https://ani.846969.xyz", "https://new.ani.sidestore.io"]

    /// The user's own server from Advanced, or nil.
    private static var ownServer: String? {
        let text = UserDefaults.standard.string(forKey: serverKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return URL(string: text)?.scheme == nil ? nil : text
    }

    /// Asks one server after the other until one answers. Apple's own refusals are not the server's fault and end it.
    private static func firstWorking<T>(_ servers: [String], _ ask: (URL) async throws -> T) async throws -> T {
        var last: Error = InstallError("No helper server is set.")
        for server in servers {
            do { return try await ask(URL(string: server)!) } catch let error as GrandSlam.Failure { throw error } catch { last = error }
            try Task.checkCancellation()
        }
        throw InstallError("No helper server works right now. Try again later, or set another under Advanced. (\(last.localizedDescription))")
    }

    /// Kept in the Keychain. Apple trusts this machine after the first two-factor code; a new one needs another code.
    struct Machine: Codable {
        let id: UUID
        let adiPb: Data
        let routingInfo: String
        let server: String

        var identifier: Data { withUnsafeBytes(of: id.uuid) { Data($0) } }
        var localUserID: String { Anisette.localUserID(id) }
    }

    /// Headers for one request. They hold a one-time password, so get new ones for every request.
    static func headers() async throws -> [String: String] {
        let machine = try await machine()
        let body = try JSONSerialization.data(withJSONObject: ["identifier": machine.identifier.base64EncodedString(), "adi_pb": machine.adiPb.base64EncodedString()])
        let (answer, otp, machineID) = try await firstWorking(servers.contains(machine.server) ? servers : [machine.server]) { server in
            var request = URLRequest(url: server.appending(path: "v3/get_headers"), timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let answer = try await json(request)
            guard let otp = answer["X-Apple-I-MD"] as? String, let machineID = answer["X-Apple-I-MD-M"] as? String else {
                throw InstallError(answer["message"] as? String ?? "no anisette data")
            }
            return (answer, otp, machineID)
        }
        let identity = ClientIdentity.current()
        return ["X-Apple-I-MD": otp, "X-Apple-I-MD-M": machineID, "X-Apple-I-MD-RINFO": answer["X-Apple-I-MD-RINFO"].map { "\($0)" } ?? machine.routingInfo,
                "X-Apple-I-MD-LU": machine.localUserID, "X-Mme-Device-Id": machine.id.uuidString, "X-MMe-Client-Info": identity.clientInfo,
                "X-Apple-Client-App-Name": GrandSlam.clientApp, "X-Apple-I-SRL-NO": GrandSlam.serialNumber,
                "X-Apple-I-Client-Time": Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .omitted)),
                "X-Apple-Locale": GrandSlam.locale, "X-Apple-I-TimeZone": TimeZone.current.abbreviation() ?? "UTC"]
    }

    /// The stored machine, or a new one when there is none or the user chose another server.
    private static func machine() async throws -> Machine {
        if let machine = Keychain.value("anisette", as: Machine.self), ownServer == nil || machine.server == ownServer { return machine }
        let machine = try await firstWorking(ownServer.map { [$0] } ?? servers) { try await provision(on: $0) }
        try Keychain.set("anisette", machine)
        return machine
    }

    /// Apple and the server meet through us: Apple's provisioning answers go to the server over a WebSocket, and back.
    private static func provision(on server: URL) async throws -> Machine {
        let id = UUID()
        let start = try await mid(GrandSlam.startProvisioning, [:], id: id)
        guard let spim = start["spim"] as? String else { throw InstallError("Apple did not start the machine setup.") }
        var components = URLComponents(url: server.appending(path: "v3/provisioning_session"), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        let socket = URLSession.shared.webSocketTask(with: components.url!)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        _ = try await receive(socket, "GiveIdentifier")
        try await send(socket, ["identifier": withUnsafeBytes(of: id.uuid) { Data($0) }.base64EncodedString()])
        _ = try await receive(socket, "GiveStartProvisioningData")
        try await send(socket, ["spim": spim])
        guard let cpim = try await receive(socket, "GiveEndProvisioningData")["cpim"] as? String else { throw InstallError("The helper server sent no setup data.") }
        let finish = try await mid(GrandSlam.finishProvisioning, ["cpim": cpim], id: id)
        guard let ptm = finish["ptm"] as? String, let tk = finish["tk"] as? String, let routing = finish["X-Apple-I-MD-RINFO"] else {
            throw InstallError("Apple did not finish the machine setup.")
        }
        try await send(socket, ["ptm": ptm, "tk": tk])
        guard let adiPb = (try await receive(socket, "ProvisioningSuccess")["adi_pb"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
            throw InstallError("The helper server could not finish the machine setup.")
        }
        return Machine(id: id, adiPb: adiPb, routingInfo: "\(routing)", server: server.absoluteString)
    }

    private static func mid(_ url: URL, _ fields: [String: Any], id: UUID) async throws -> [String: Any] {
        let identity = ClientIdentity.current()
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = try GrandSlam.provisioningBody(fields)
        for (key, value) in ["Content-Type": identity.contentType, "User-Agent": identity.userAgent, "Accept-Language": "en_US",
                             "X-Apple-I-MD-LU": localUserID(id), "X-Mme-Device-Id": id.uuidString, "X-MMe-Client-Info": identity.clientInfo,
                             "X-Apple-Client-App-Name": GrandSlam.clientApp, "X-Apple-I-SRL-NO": GrandSlam.serialNumber] {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw InstallError("Apple answered with HTTP \(status) during machine setup.") }
        return try GrandSlam.response(data)
    }

    private static func json(_ request: URLRequest) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw InstallError("The helper server's answer could not be read.") }
        return answer
    }

    private static func receive(_ socket: URLSessionWebSocketTask, _ expected: String) async throws -> [String: Any] {
        let data: Data
        switch try await socket.receive() {
        case .data(let bytes): data = bytes
        case .string(let text): data = Data(text.utf8)
        @unknown default: data = Data()
        }
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard message["result"] as? String == expected else {
            throw InstallError("The helper server stopped the machine setup: \(message["message"] as? String ?? message["result"] as? String ?? "no answer").")
        }
        return message
    }

    private static func send(_ socket: URLSessionWebSocketTask, _ message: [String: String]) async throws {
        try await socket.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)))
    }

    private static func localUserID(_ id: UUID) -> String {
        SHA256.hash(data: Data(id.uuidString.utf8)).map { String(format: "%02X", $0) }.joined()
    }
}
