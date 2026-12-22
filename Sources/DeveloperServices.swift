import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking // check/ builds this on Linux
#endif

/// Xcode's plist API for developer accounts (protocol QH65B2), with only the calls renewal needs.
/// It never creates App IDs or certificates and never revokes anything: a free account has few of each.
/// Action and field names are as in xtool and AltStore.
struct DeveloperServices: Sendable {
    static let base = URL(string: "https://developerservices2.apple.com/services/QH65B2/")!
    static let clientID = "XABBG36SBA"
    static let xcodeVersion = "26.5 (17F42)"

    /// What the sign-in gives: an app token for Xcode, which Apple lets expire.
    struct Session: Codable, Sendable {
        let adsid: String
        let token: String
        let expiry: Date
    }

    struct Failure: LocalizedError {
        let code: Int
        let message: String
        var errorDescription: String? { "\(message) (\(code))" }
        /// The token ran out early: sign in again with the stored password and retry once.
        var sessionExpired: Bool { code == 1100 || code == 401 || code == 403 }
    }

    struct Team: Equatable { let id, name: String }
    struct Certificate: Equatable { let serial: String; let content: Data?; let name: String }
    struct Device: Equatable { let udid, name: String }
    struct AppID: Equatable { let id, bundleID: String }

    let session: Session
    let team: String?
    /// Fresh anisette headers for each request.
    let anisette: @Sendable () async throws -> [String: String]

    func teams() async throws -> [Team] { Self.teams(try await call("listTeams.action")) }
    func certificates() async throws -> [Certificate] { Self.certificates(try await call("ios/listAllDevelopmentCerts.action")) }
    func devices() async throws -> [Device] { Self.devices(try await call("ios/listDevices.action")) }
    func appIDs() async throws -> [AppID] { Self.appIDs(try await call("ios/listAppIds.action")) }

    /// Only for this iPhone when it is missing from the team, which should not happen after an install from the PC.
    func addDevice(_ udid: String, name: String) async throws {
        _ = try await call("ios/addDevice.action", ["deviceNumber": udid, "name": name, "DTDK_Platform": "ios"])
    }

    /// The team's profile for one App ID: valid 7 days, for the team's devices and certificates.
    func profile(for appID: AppID) async throws -> Data {
        let answer = try await call("ios/downloadTeamProvisioningProfile.action", ["appIdId": appID.id, "DTDK_Platform": "ios"])
        guard let profile = Self.profile(answer) else { throw Failure(code: -1, message: "Apple sent no profile for \(appID.bundleID)") }
        return profile
    }

    private func call(_ action: String, _ fields: [String: String] = [:]) async throws -> [String: Any] {
        let request = try request(action, fields, anisette: try await anisette())
        let (data, response) = try await URLSession.shared.data(for: request)
        return try Self.answer(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func request(_ action: String, _ fields: [String: String], anisette: [String: String]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: action + "?clientId=" + Self.clientID, relativeTo: Self.base)!.absoluteURL)
        request.httpMethod = "POST"
        var body = ["clientId": Self.clientID, "protocolVersion": "QH65B2", "requestId": UUID().uuidString.uppercased()]
        body["teamId"] = team
        body.merge(fields) { $1 }
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        let headers = ["Content-Type": "text/x-xml-plist", "Accept": "text/x-xml-plist", "Accept-Language": "en-us", "User-Agent": "Xcode",
                       "X-Apple-App-Info": GrandSlam.xcodeApp, "X-Xcode-Version": Self.xcodeVersion,
                       "X-Apple-I-Identity-Id": session.adsid, "X-Apple-GS-Token": session.token]
        for (key, value) in anisette.merging(headers, uniquingKeysWith: { $1 }) { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    // MARK: Answers

    /// The answer, or Apple's error: resultCode 0 is success, and userString says what went wrong.
    static func answer(_ data: Data, status: Int) throws -> [String: Any] {
        guard let answer = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure(code: status, message: status == 200 ? "Apple's answer could not be read" : "Apple answered with HTTP \(status)")
        }
        let code = answer["resultCode"] as? Int ?? Int(answer["resultCode"] as? String ?? "") ?? (status == 200 ? 0 : status)
        guard code == 0 else {
            throw Failure(code: code, message: answer["userString"] as? String ?? answer["resultString"] as? String ?? "Apple refused the request")
        }
        return answer
    }

    static func teams(_ answer: [String: Any]) -> [Team] {
        list(answer, "teams").compactMap { item in (item["teamId"] as? String).map { Team(id: $0, name: item["name"] as? String ?? $0) } }
    }

    static func certificates(_ answer: [String: Any]) -> [Certificate] {
        list(answer, "certificates").compactMap { item in
            (item["serialNumber"] as? String ?? item["serialNum"] as? String).map {
                Certificate(serial: $0, content: item["certContent"] as? Data, name: item["name"] as? String ?? "")
            }
        }
    }

    static func devices(_ answer: [String: Any]) -> [Device] {
        list(answer, "devices").compactMap { item in (item["deviceNumber"] as? String).map { Device(udid: $0, name: item["name"] as? String ?? "") } }
    }

    static func appIDs(_ answer: [String: Any]) -> [AppID] {
        list(answer, "appIds").compactMap { item in
            guard let id = item["appIdId"] as? String, let bundleID = item["identifier"] as? String else { return nil }
            return AppID(id: id, bundleID: bundleID)
        }
    }

    static func profile(_ answer: [String: Any]) -> Data? {
        (answer["provisioningProfile"] as? [String: Any])?["encodedProfile"] as? Data
    }

    private static func list(_ answer: [String: Any], _ key: String) -> [[String: Any]] { answer[key] as? [[String: Any]] ?? [] }

    // MARK: Choosing

    /// Serials are hex; Apple drops leading zeros in some places and not in others.
    static func sameSerial(_ a: String, _ b: String) -> Bool {
        func normal(_ hex: String) -> Substring { hex.uppercased().drop { $0 == "0" } }
        return normal(a) == normal(b)
    }

    /// The account's entry for the certificate XLauncher signs with, found by its content or its serial.
    static func certificate(_ certificates: [Certificate], der: Data, serial: String) -> Certificate? {
        certificates.first { $0.content == der } ?? certificates.first { sameSerial($0.serial, serial) }
    }

    /// The App ID of every bundle, or which ones are missing. XLauncher never makes App IDs (a free account gets 10 a week).
    static func appIDs(for bundleIDs: [String], in appIDs: [AppID]) throws -> [String: AppID] {
        var found: [String: AppID] = [:]
        for bundleID in bundleIDs { found[bundleID] = appIDs.first { $0.bundleID == bundleID } }
        let missing = bundleIDs.filter { found[$0] == nil }
        guard missing.isEmpty else {
            throw Failure(code: -1, message: "Your Apple account has no App ID for \(missing.joined(separator: ", ")). Install XLauncher from the PC once")
        }
        return found
    }

    /// Devices in the installed profile that the team no longer has.
    static func missingDevices(_ profileDevices: [String], team: [Device]) -> [String] {
        profileDevices.filter { udid in !team.contains { $0.udid.caseInsensitiveCompare(udid) == .orderedSame } }
    }
}
