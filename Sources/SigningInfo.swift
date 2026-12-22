import Foundation

/// When this install was signed and when it stops opening, read from Apple's profile inside the app.
struct SigningInfo: Decodable {
    let signed: Date
    let expires: Date
    let team: [String]?
    /// The UDIDs it runs on.
    let devices: [String]?
    /// The certificates it accepts, in DER form.
    let certificates: [Data]?

    enum CodingKeys: String, CodingKey {
        case signed = "CreationDate"
        case expires = "ExpirationDate"
        case team = "TeamIdentifier"
        case devices = "ProvisionedDevices"
        case certificates = "DeveloperCertificates"
    }

    /// Automatic renewal starts 2 days before the end and tries at most once a day, so a failure leaves a day to fix it.
    func needsRenewal(now: Date = .now, lastTry: Date?) -> Bool {
        expires.timeIntervalSince(now) < 2 * 86400 && lastTry.map { now.timeIntervalSince($0) >= 86400 } ?? true
    }

    /// The profile is a plist wrapped in a binary signature.
    init?(profile: Data) {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let info = try? PropertyListDecoder().decode(Self.self, from: Data(profile[start.lowerBound..<end.upperBound]))
        else { return nil }
        self = info
    }

    static func current() -> SigningInfo? {
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap(SigningInfo.init(profile:))
    }
}
