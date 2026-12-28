import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking // check/ builds this on Linux
#endif

/// Xcode's plist API for developer accounts (protocol QH65B2), with only the calls renewal needs.
/// It never creates App IDs or certificates and never revokes one: a free account has few of each.
/// App IDs and profiles come from the newer JSON API (v1), as in xtool: on a free account the plist API stops listing
/// an App ID 7 days after it was made, although it still exists and works.
/// Action and field names are as in xtool and AltStore.
struct DeveloperServices: Sendable {
    static let base = URL(string: "https://developerservices2.apple.com/services/QH65B2/")!
    static let jsonBase = URL(string: "https://developerservices2.apple.com/services/v1/")!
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
    struct Certificate: Equatable { let id, serial: String; let content: Data?; let name: String }
    struct Device: Equatable { let id, udid, name: String }
    struct AppID: Equatable { let id, bundleID: String }

    let session: Session
    let team: String?
    /// Fresh anisette headers for each request.
    let anisette: @Sendable () async throws -> [String: String]

    func teams() async throws -> [Team] { Self.teams(try await call("listTeams.action")) }
    func certificates() async throws -> [Certificate] { Self.certificates(try await call("ios/listAllDevelopmentCerts.action")) }
    func devices() async throws -> [Device] { Self.devices(try await call("ios/listDevices.action")) }
    func appIDs() async throws -> [AppID] { Self.appIDs(try await json("GET", "bundleIds", ["limit": "200"])) }

    /// Only for this iPhone when it is missing from the team: a free account forgets it after 7 days.
    func addDevice(_ udid: String, name: String) async throws {
        _ = try await call("ios/addDevice.action", ["deviceNumber": udid, "name": name, "DTDK_Platform": "ios"])
    }

    /// A new profile for one App ID, valid 7 days. It takes the place of the one xtool or an earlier renewal made, as Apple
    /// wants every name once. An installed app keeps the profile inside it, so this never stops one.
    func newProfile(for appID: AppID, devices: [Device], certificate: Certificate) async throws -> Data {
        let name = "XTL profile \(appID.id)" // xtool's name for it, so the PC and the iPhone replace each other's
        for old in Self.items(try await json("GET", "profiles", ["filter[name]": name, "limit": "200"])) where old.attributes["name"] as? String == name {
            _ = try await json("DELETE", "profiles/\(old.id)")
        }
        func link(_ type: String, _ id: String) -> [String: Any] { ["type": type, "id": id] }
        let body: [String: Any] = ["type": "profiles", "attributes": ["name": name, "profileType": "IOS_APP_DEVELOPMENT"], "relationships": [
            "bundleId": ["data": link("bundleIds", appID.id)], "devices": ["data": devices.map { link("devices", $0.id) }],
            "certificates": ["data": [link("certificates", certificate.id)]]]]
        for attempt in 1... {
            do {
                guard let profile = Self.profile(try await json("POST", "profiles", body: body)) else { break }
                return profile
            } catch let error as Failure where error.message.contains("no current IOS devices") && attempt < 8 {
                try await Task.sleep(for: .seconds(4)) // a device added just now takes Apple a while
            }
        }
        throw Failure(code: -1, message: "Apple sent no profile for \(appID.bundleID)")
    }

    private func json(_ method: String, _ path: String, _ query: [String: String] = [:], body: [String: Any]? = nil) async throws -> [String: Any] {
        let request = try jsonRequest(method, path, query, body: body, anisette: try await anisette())
        let (data, response) = try await URLSession.shared.data(for: request)
        return try Self.jsonAnswer(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Always a POST: Xcode names the real method in a header, and puts the query and the team into the body.
    func jsonRequest(_ method: String, _ path: String, _ query: [String: String], body: [String: Any]?, anisette: [String: String]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: Self.jsonBase)!.absoluteURL)
        request.httpMethod = "POST"
        if var body {
            body["attributes"] = (body["attributes"] as? [String: Any] ?? [:]).merging(["teamId": team ?? ""]) { $1 }
            request.httpBody = try JSONSerialization.data(withJSONObject: ["data": body])
        } else {
            var parts = URLComponents()
            parts.queryItems = query.merging(["teamId": team ?? ""]) { $1 }.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpBody = try JSONSerialization.data(withJSONObject: ["urlEncodedQueryParams": parts.percentEncodedQuery ?? ""])
            request.setValue(method, forHTTPHeaderField: "X-HTTP-Method-Override")
        }
        setHeaders(of: &request, type: "application/vnd.api+json", anisette: anisette)
        return request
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
        setHeaders(of: &request, type: "text/x-xml-plist", anisette: anisette)
        return request
    }

    private func setHeaders(of request: inout URLRequest, type: String, anisette: [String: String]) {
        let headers = ["Content-Type": type, "Accept": type, "Accept-Language": "en-us", "User-Agent": "Xcode",
                       "X-Apple-App-Info": GrandSlam.xcodeApp, "X-Xcode-Version": Self.xcodeVersion,
                       "X-Apple-I-Identity-Id": session.adsid, "X-Apple-GS-Token": session.token]
        for (key, value) in anisette.merging(headers, uniquingKeysWith: { $1 }) { request.setValue(value, forHTTPHeaderField: key) }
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
                Certificate(id: item["certificateId"] as? String ?? "", serial: $0, content: item["certContent"] as? Data, name: item["name"] as? String ?? "")
            }
        }
    }

    static func devices(_ answer: [String: Any]) -> [Device] {
        list(answer, "devices").compactMap { item in (item["deviceNumber"] as? String).map { Device(id: item["deviceId"] as? String ?? "", udid: $0, name: item["name"] as? String ?? "") } }
    }

    static func appIDs(_ answer: [String: Any]) -> [AppID] {
        items(answer).compactMap { item in (item.attributes["identifier"] as? String).map { AppID(id: item.id, bundleID: $0) } }
    }

    static func profile(_ answer: [String: Any]) -> Data? {
        items(answer).first.flatMap { $0.attributes["profileContent"] as? String }.flatMap { Data(base64Encoded: $0) }
    }

    /// The JSON API's answer; a DELETE has none. Its errors are a list, of which the first says what went wrong.
    static func jsonAnswer(_ data: Data, status: Int) throws -> [String: Any] {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status), answer != nil || data.isEmpty else {
            let error = (answer?["errors"] as? [[String: Any]])?.first
            throw Failure(code: status, message: error?["detail"] as? String ?? error?["title"] as? String ?? "Apple answered with HTTP \(status)")
        }
        return answer ?? [:]
    }

    /// "data" is one thing or a list of them.
    private static func items(_ answer: [String: Any]) -> [(id: String, attributes: [String: Any])] {
        (answer["data"] as? [[String: Any]] ?? (answer["data"] as? [String: Any]).map { [$0] } ?? []).compactMap { item in
            (item["id"] as? String).map { ($0, item["attributes"] as? [String: Any] ?? [:]) }
        }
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
