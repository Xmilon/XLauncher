import Foundation

/// Apple's sign-in service ("GrandSlam"), the parts without cryptography or network, so check/ can test them on the PC.
/// Field names follow xtool's GrandSlam code (MIT, Copyright (c) 2020 Kabir Oberai).
enum GrandSlam {
    static let service = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
    static let trustedDevice = URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!
    static let validate = URL(string: "https://gsa.apple.com/grandslam/GsService2/validate")!
    static let phone = URL(string: "https://gsa.apple.com/auth/verify/phone")!
    static let phoneCode = URL(string: "https://gsa.apple.com/auth/verify/phone/securitycode")!
    static let startProvisioning = URL(string: "https://gsa.apple.com/grandslam/MidService/startMachineProvisioning")!
    static let finishProvisioning = URL(string: "https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning")!
    static let protocols = ["s2k", "s2k_fo"]
    static let xcodeApp = "com.apple.gs.xcode.auth"
    /// Since 2026-12-25 Apple refuses a sign-in that does not name its app, and says the password is wrong (-20970).
    static let clientApp = "Xcode"
    /// Without any serial number Apple answers "possible environment mismatch" (-29004). The one xtool sends too.
    static let serialNumber = "C02000000000"

    struct Failure: LocalizedError {
        let code: Int
        let message: String
        var errorDescription: String? { "\(message) (\(code))" }
    }

    /// One operation (init, complete, apptokens). Apple's own client sends the anisette headers inside it too.
    static func body(_ operation: String, user: String, anisette: [String: String], _ fields: [String: Any]) throws -> Data {
        var client: [String: Any] = ["bootstrap": true, "icscrec": true, "pbe": false, "prkgen": true, "svct": "iCloud", "capp": clientApp, "loc": locale]
        client.merge(anisette) { $1 }
        var request: [String: Any] = ["o": operation, "u": user, "cpd": client]
        request.merge(fields) { $1 }
        return try PropertyListSerialization.data(fromPropertyList: ["Header": ["Version": "1.0.1"], "Request": request], format: .xml, options: 0)
    }

    /// The machine provisioning requests have no operation, only fields.
    static func provisioningBody(_ fields: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["Header": [String: Any](), "Request": fields], format: .xml, options: 0)
    }

    /// The answer's Response, or Apple's error message.
    static func response(_ data: Data) throws -> [String: Any] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let response = root["Response"] as? [String: Any] else {
            throw Failure(code: -1, message: "Apple's answer could not be read")
        }
        try check(response["Status"] as? [String: Any] ?? [:])
        return response
    }

    /// Status dictionaries carry ec (0 or an error code) and em (the message). Numbers sometimes come as text.
    static func check(_ status: [String: Any]) throws {
        let code = status["ec"] as? Int ?? Int(status["ec"] as? String ?? "") ?? 0
        guard code == 0 else { throw Failure(code: code, message: status["em"] as? String ?? "Apple refused the request") }
    }

    /// "trustedDeviceSecondaryAuth" or "secondaryAuth" when Apple wants a code before it trusts this device; nil when not.
    static func secondFactor(_ response: [String: Any]) -> String? {
        let kind = (response["Status"] as? [String: Any])?["au"] as? String
        return kind == "trustedDeviceSecondaryAuth" || kind == "secondaryAuth" ? kind : nil
    }

    /// What both sides hashed during the exchange; Apple signs it in "np" so nobody in between can downgrade it.
    static func transcript(selected: String, spd: Data, sc: Data?) -> Data {
        func sized(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) } + data }
        return Data((protocols.joined(separator: ",") + "||" + selected + "|").utf8) + sized(spd) + Data("|".utf8)
            + (sc.map(sized) ?? Data()) + Data("|".utf8)
    }

    /// Apple refuses "en_US@rg=..." and wants just "en_US".
    static var locale: String {
        guard let language = Locale.current.language.languageCode?.identifier, let region = Locale.current.region?.identifier else { return "en_US" }
        return "\(language)_\(region)"
    }
}

/// How XLauncher introduces itself to Apple. Apple broke clients several times in late 2026 over these headers,
/// so each can be changed in the Updater without a new build; empty means the default here.
struct ClientIdentity: Equatable, Sendable {
    static let clientInfoKey = "clientInfo", userAgentKey = "clientUserAgent", contentTypeKey = "clientContentType"
    /// A Mac: the anisette servers are Macs, and Apple refuses a platform that does not match them (-80045, -80046).
    /// "Mac OS X;" and not "macOS;", which Apple's edge answered with 503 since 2026-11-20.
    static let standard = ClientIdentity(clientInfo: "<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
                                         userAgent: "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0", contentType: "text/xml")
    var clientInfo: String
    var userAgent: String
    var contentType: String

    static func current(_ defaults: UserDefaults = .standard) -> ClientIdentity {
        func value(_ key: String, _ standard: String) -> String {
            let text = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespaces) ?? ""
            return text.isEmpty ? standard : text
        }
        return ClientIdentity(clientInfo: value(clientInfoKey, standard.clientInfo), userAgent: value(userAgentKey, standard.userAgent),
                              contentType: value(contentTypeKey, standard.contentType))
    }
}
