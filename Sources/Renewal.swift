import Foundation
import Security
import UIKit
import UserNotifications

/// Renews XLauncher's 7-day signature on the iPhone: fresh profiles from Apple for the App IDs it already has and the
/// certificate imported from the PC, then the same sign-and-install as an update (SelfUpdate). It creates no App IDs
/// and never touches certificates, so the PC keeps working too. When it fails, nothing changes and the PC still renews.
@MainActor @Observable final class Renewal {
    static let shared = Renewal()
    /// Set once the first-open question was answered, either way.
    static let askedKey = "askedRenewal"

    struct Account: Codable {
        let appleID: String
        /// Empty when the sign-in was copied from the PC (tools/phone signin): then the token works until it runs out.
        let password: String
    }

    /// tools/phone signin leaves the PC's xtool sign-in here once; it moves into the Keychain at once.
    static let fromPC = sharedFolder.appending(path: "pc-signin.json")

    /// From Launcher.activate. The file is deleted whatever happens, so the token never stays in a plain file.
    func importFromPC() {
        struct PC: Decodable { let appleID, adsid, token: String; let expiry: Double; let machine: Anisette.Machine }
        guard let data = try? Data(contentsOf: Self.fromPC) else { return }
        try? FileManager.default.removeItem(at: Self.fromPC)
        do {
            let pc = try JSONDecoder().decode(PC.self, from: data)
            // Apple ties the token to the machine that got it, so the PC's anisette machine comes along.
            try Keychain.set("anisette", pc.machine)
            // The password from signing in on the iPhone stays: with it the next sign-in needs no PC.
            let known = Keychain.value("account", as: Account.self)
            try Keychain.set("account", Account(appleID: pc.appleID, password: known?.appleID.lowercased() == pc.appleID.lowercased() ? known?.password ?? "" : ""))
            try Keychain.set("session", DeveloperServices.Session(adsid: pc.adsid, token: pc.token, expiry: Date(timeIntervalSince1970: pc.expiry)))
            appleID = pc.appleID
            note(error: nil)
        } catch {
            note(error: "The sign-in from the PC could not be read: \(error.localizedDescription)")
        }
    }

    private(set) var appleID = Keychain.value("account", as: Account.self)?.appleID
    /// What a running renewal does right now.
    private(set) var step: String?
    private(set) var lastTry = UserDefaults.standard.object(forKey: "renewalTry") as? Date
    private(set) var lastError = UserDefaults.standard.string(forKey: "renewalError")

    /// Keeps the password, so later renewals need nobody. askCode shows the code sheet when Apple asks for one.
    func signIn(_ appleID: String, password: String, askCode: @escaping AppleAuth.AskCode) async throws {
        let session = try await AppleAuth.signIn(appleID, password: password, askCode: askCode)
        try Keychain.set("account", Account(appleID: appleID, password: password))
        try Keychain.set("session", session)
        self.appleID = appleID
        note(error: nil)
    }

    /// Keeps the anisette machine, so signing in again needs no new code.
    func signOut() {
        try? Keychain.set("account", nil as Account?)
        try? Keychain.set("session", nil as DeveloperServices.Session?)
        appleID = nil
        note(error: nil)
    }

    /// From Launcher.activate and the background check. Not while apps are open: the install closes XLauncher.
    func renewIfDue() async {
        guard appleID != nil, step == nil, !Updater.shared.isBusy, Switcher.shared.openIDs.isEmpty,
              SigningInfo.current()?.needsRenewal(lastTry: lastTry) == true else { return }
        await renew()
    }

    /// iOS closes XLauncher when the install works, so this only comes back on failure.
    func renew() async {
        guard step == nil, let signing = SigningInfo.current() else { return }
        lastTry = .now
        UserDefaults.standard.set(lastTry, forKey: "renewalTry")
        step = "Asking Apple for new profiles"
        do {
            let profiles = try await Self.freshProfiles(for: signing)
            let until = profiles.values.compactMap { SigningInfo(profile: $0)?.expires }.min() ?? signing.expires
            try await SelfUpdate.reinstallThisVersion(profiles: profiles) { text in
                Task { @MainActor in
                    Renewal.shared.step = text
                    // The last step before iOS closes XLauncher; taken back if the install fails.
                    if text == "Installing" { Renewal.notify("XLauncher renewed", "It works until \(until.formatted(date: .abbreviated, time: .shortened)). Open it again.", after: 10) }
                }
            }
            note(error: nil)
        } catch {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["renewal"])
            note(error: error.localizedDescription)
            Self.notify("XLauncher could not renew itself", "\(error.localizedDescription) Renew from the PC before \(signing.expires.formatted(date: .abbreviated, time: .shortened)).")
        }
        step = nil
    }

    private func note(error: String?) {
        lastError = error
        UserDefaults.standard.set(error, forKey: "renewalError")
    }

    private static func notify(_ title: String, _ body: String, after seconds: TimeInterval? = nil) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "renewal", content: content,
                                                        trigger: seconds.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }))
        }
    }

    // MARK: Apple

    /// One new profile per bundle of this install, keyed as SelfUpdate.adopt wants them.
    private nonisolated static func freshProfiles(for signing: SigningInfo) async throws -> [String: Data] {
        guard let account = Keychain.value("account", as: Account.self) else { throw InstallError("Sign in first.") }
        guard let der = XLCertificateDER(), let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw InstallError("Import the certificate from the PC first.")
        }
        let serial = (SecCertificateCopySerialNumberData(certificate, nil) as Data?)?.hex ?? ""
        let parts = bundles()
        var session = Keychain.value("session", as: DeveloperServices.Session.self)
        var signedInAgain = false
        while true {
            if session == nil || session!.expiry < .now + 3600 {
                guard !account.password.isEmpty else {
                    throw InstallError("The sign-in copied from the PC ran out. On the PC run tools/phone signin again, or sign in here with your password.")
                }
                session = try await AppleAuth.signIn(account.appleID, password: account.password, askCode: nil)
                try Keychain.set("session", session)
                signedInAgain = true
            }
            do {
                return try await profiles(DeveloperServices(session: session!, team: signing.team?.first) { try await Anisette.headers() },
                                          signing: signing, parts: parts, der: der, serial: serial)
            } catch let error as DeveloperServices.Failure where error.sessionExpired && !signedInAgain && !account.password.isEmpty {
                session = nil // Apple ended the token early: sign in once more with the stored password
            }
        }
    }

    private nonisolated static func profiles(_ services: DeveloperServices, signing: SigningInfo, parts: [String: String], der: Data, serial: String) async throws -> [String: Data] {
        guard let team = services.team, try await services.teams().contains(where: { $0.id == team }) else {
            throw InstallError("This is not the Apple account that signed XLauncher. Sign out and sign in with that one.")
        }
        guard let certificate = DeveloperServices.certificate(try await services.certificates(), der: der, serial: serial) else {
            throw InstallError("""
                The certificate XLauncher signs with is no longer on your Apple account, probably because the PC made a new one. \
                On the PC, run xlauncher renew: it hands over the new one. \
                XLauncher never makes a certificate itself: that would stop the PC's.
                """)
        }
        var devices = try await services.devices()
        let missing = DeveloperServices.missingDevices(signing.devices ?? [], team: devices)
        if !missing.isEmpty {
            // With one device in the profile, it is this iPhone: put it back. With more, there is no telling which one this is.
            guard missing.count == 1, signing.devices?.count == 1 else { throw InstallError("Some devices were removed from your Apple account. Install from the PC once.") }
            try await services.addDevice(missing[0], name: await MainActor.run { UIDevice.current.name })
            devices = try await services.devices()
        }
        let appIDs = try DeveloperServices.appIDs(for: Array(Set(parts.values)), in: try await services.appIDs())
        var profiles: [String: Data] = [:]
        for (part, bundleID) in parts {
            let profile = try await services.newProfile(for: appIDs[bundleID]!, devices: devices, certificate: certificate)
            guard let info = SigningInfo(profile: profile), info.expires > signing.expires else { throw InstallError("Apple's new profile for \(bundleID) is not newer.") }
            guard info.certificates?.contains(der) == true else { throw InstallError("Apple's new profile for \(bundleID) does not include XLauncher's certificate.") }
            profiles[part] = profile
        }
        return profiles
    }

    /// The installed app and its extensions with their bundle IDs.
    private nonisolated static func bundles() -> [String: String] {
        let app = Bundle.main.bundleURL
        let plugins = (try? FileManager.default.contentsOfDirectory(atPath: app.appending(path: "PlugIns").path)) ?? []
        var parts: [String: String] = [:]
        for part in ["."] + plugins.filter({ $0.hasSuffix(".appex") }).map({ "PlugIns/\($0)" }) {
            parts[part] = Bundle(url: app.appending(path: part))?.bundleIdentifier
        }
        return parts
    }
}
