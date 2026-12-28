import CommonCrypto
import CryptoKit
import Foundation

/// Signs in to an Apple account the way Xcode does, for a token the developer services accept.
/// Ported from xtool's GrandSlam code (MIT, Copyright (c) 2020 Kabir Oberai); the messages themselves are in GrandSlam.swift.
enum AppleAuth {
    enum SecondFactor: Sendable { case code(String), sms }
    /// Asks the user for the code Apple sent; true when it went by SMS. Nil: they cancelled.
    typealias AskCode = @Sendable (_ bySMS: Bool) async -> SecondFactor?

    /// askCode is nil for a renewal in the background: when Apple wants a code then, the user has to sign in again.
    static func signIn(_ appleID: String, password: String, askCode: AskCode?) async throws -> DeveloperServices.Session {
        let user = appleID.lowercased() // Apple's SRP wants it in lowercase
        var login: Login
        do { login = try await authenticate(user, password) } catch let error as GrandSlam.Failure where error.code == -22410 && askCode != nil {
            // "Try again", says Apple about a machine that was made under other version numbers. A new one helps.
            let old = Keychain.value("anisette", as: Anisette.Machine.self)
            try Keychain.set("anisette", nil as Anisette.Machine?)
            do { login = try await authenticate(user, password) } catch {
                try? Keychain.set("anisette", old) // the token of before belongs to it
                throw error
            }
        }
        if let kind = login.secondFactor {
            guard let askCode else { throw InstallError("Apple wants a code from your other devices. Sign in again in the Updater.") }
            try await confirm(kind, login, askCode)
            login = try await authenticate(user, password)
            if login.secondFactor != nil { throw InstallError("Apple still wants a code. Try again later.") }
        }
        return try await appToken(login)
    }

    private struct Login {
        let adsid, idmsToken: String
        let sk, cookie: Data
        let secondFactor: String?
    }

    private static func authenticate(_ user: String, _ password: String) async throws -> Login {
        let srp = SRP(privateKey: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }), hash: sha256)
        let start = try await operation("init", user, ["ps": GrandSlam.protocols, "A2k": srp.publicKey])
        guard let selected = start["sp"] as? String, let salt = start["s"] as? Data, let rounds = start["i"] as? Int,
              let serverKey = start["B"] as? Data, let cookie = start["c"] as? String else { throw InstallError("Apple's sign-in answer was incomplete.") }
        let hashed = sha256(Data(password.utf8))
        // s2k_fo is the older form: the hash as hex text.
        let passwordKey = pbkdf2(selected == "s2k_fo" ? Data(hashed.map { String(format: "%02hhx", $0) }.joined().utf8) : hashed, salt: salt, rounds: rounds)
        guard let proof = srp.proof(username: user, passwordKey: passwordKey, salt: salt, serverKey: serverKey) else { throw InstallError("Apple's sign-in answer was invalid.") }
        let done = try await operation("complete", user, ["c": cookie, "M1": proof.m1])
        guard let m2 = done["M2"] as? Data, let spd = done["spd"] as? Data, let np = done["np"] as? Data, m2 == proof.m2,
              np == hmac(GrandSlam.transcript(selected: selected, spd: spd, sc: done["sc"] as? Data), key: hmac(Data("HMAC key:".utf8), key: proof.key))
        else { throw InstallError("Apple's sign-in answer did not check out.") }
        let decrypted = try aesCBC(spd, key: hmac(Data("extra data key:".utf8), key: proof.key), iv: hmac(Data("extra data iv:".utf8), key: proof.key).prefix(16))
        guard let account = try? PropertyListSerialization.propertyList(from: decrypted, format: nil) as? [String: Any],
              let adsid = account["adsid"] as? String, let idmsToken = account["GsIdmsToken"] as? String,
              let sk = account["sk"] as? Data, let accountCookie = account["c"] as? Data else { throw InstallError("Apple's sign-in answer could not be read.") }
        return Login(adsid: adsid, idmsToken: idmsToken, sk: sk, cookie: accountCookie, secondFactor: GrandSlam.secondFactor(done))
    }

    /// A code from a trusted device, or by SMS when there is none or the user asks for it.
    private static func confirm(_ kind: String, _ login: Login, _ askCode: AskCode) async throws {
        var bySMS = kind == "secondaryAuth"
        if bySMS { try await sendSMS(login) } else { _ = try? await twoFactor(GrandSlam.trustedDevice, login) } // a refusal still lets a code from Settings work
        while true {
            switch await askCode(bySMS) {
            case nil: throw InstallError("Sign-in cancelled.")
            case .sms:
                try await sendSMS(login)
                bySMS = true
            case .code(let code):
                if bySMS {
                    let body = try JSONSerialization.data(withJSONObject: ["securityCode": ["code": code], "phoneNumber": ["id": 1], "mode": "sms"])
                    try await twoFactor(GrandSlam.phoneCode, login, method: "POST", json: body)
                } else {
                    try await twoFactor(GrandSlam.validate, login, extra: ["security-code": code])
                }
                return
            }
        }
    }

    private static func sendSMS(_ login: Login) async throws {
        try await twoFactor(GrandSlam.phone, login, method: "PUT", json: try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": 1], "mode": "sms"]))
    }

    private static func appToken(_ login: Login) async throws -> DeveloperServices.Session {
        var checksum = HMAC<SHA256>(key: SymmetricKey(data: login.sk))
        for part in ["apptokens", login.adsid, GrandSlam.xcodeApp] { checksum.update(data: Data(part.utf8)) }
        let answer = try await operation("apptokens", login.adsid, ["app": [GrandSlam.xcodeApp], "c": login.cookie, "t": login.idmsToken,
                                                                   "checksum": Data(checksum.finalize())])
        // AES-GCM under sk: "XYZ" as extra data, a 16-byte nonce, then the text and a 16-byte tag.
        guard let sealed = answer["et"] as? Data, sealed.count > 35 else { throw InstallError("Apple sent no token.") }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: sealed[3..<19]), ciphertext: sealed[19..<(sealed.count - 16)], tag: sealed.suffix(16))
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: login.sk), authenticating: sealed.prefix(3))
        guard let tokens = (try? PropertyListSerialization.propertyList(from: plain, format: nil) as? [String: Any])?["t"] as? [String: Any],
              let token = tokens[GrandSlam.xcodeApp] as? [String: Any], let value = token["token"] as? String, let expiry = token["expiry"] as? Int
        else { throw InstallError("Apple's token could not be read.") }
        return .init(adsid: login.adsid, token: value, expiry: Date(timeIntervalSince1970: Double(expiry) / 1000))
    }

    // MARK: Requests

    private static func operation(_ name: String, _ user: String, _ fields: [String: Any]) async throws -> [String: Any] {
        let identity = ClientIdentity.current()
        var request = URLRequest(url: GrandSlam.service, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = try GrandSlam.body(name, user: user, anisette: try await Anisette.headers(), fields)
        for (key, value) in ["Content-Type": identity.contentType, "X-MMe-Client-Info": identity.clientInfo, "Accept": "*/*", "User-Agent": identity.userAgent,
                             "X-Apple-Client-App-Name": GrandSlam.clientApp, "X-Apple-I-SRL-NO": GrandSlam.serialNumber] {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return try GrandSlam.response(try await send(request))
    }

    @discardableResult
    private static func twoFactor(_ url: URL, _ login: Login, method: String = "GET", json: Data? = nil, extra: [String: String] = [:]) async throws -> Data {
        let identity = ClientIdentity.current()
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.httpBody = json
        var headers = try await Anisette.headers()
        headers.merge(["Accept": json == nil ? "application/x-buddyml" : "application/json", "Content-Type": json == nil ? "application/x-plist" : "application/json",
                       "User-Agent": identity.userAgent, "X-MMe-Client-Info": identity.clientInfo, "X-Apple-App-Info": GrandSlam.xcodeApp,
                       "X-Xcode-Version": DeveloperServices.xcodeVersion,
                       "X-Apple-Identity-Token": Data("\(login.adsid):\(login.idmsToken)".utf8).base64EncodedString()]) { $1 }
        for (key, value) in headers.merging(extra, uniquingKeysWith: { $1 }) { request.setValue(value, forHTTPHeaderField: key) }
        let data = try await send(request)
        // A wrong code comes back as a status inside a plist.
        if let answer = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            try GrandSlam.check(answer["Status"] as? [String: Any] ?? answer)
        }
        return data
    }

    /// A new connection every time: Apple's sign-in service drops reused ones (AltSign #52).
    /// It also answers 503 now and then for no reason, so that is asked again, as xtool does.
    private static func send(_ request: URLRequest) async throws -> Data {
        var data = Data(), status = 503
        for attempt in 0..<5 where status == 503 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(400 << attempt)) }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (answer, response) = try await session.data(for: request)
            (data, status) = (answer, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard (200..<300).contains(status) else {
            throw InstallError(status == 503 ? "Apple's sign-in is busy (HTTP 503). It often works again 30 minutes later." : "Apple answered with HTTP \(status).")
        }
        return data
    }

    // MARK: Cryptography

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    private static func hmac(_ data: Data, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    private static func pbkdf2(_ password: Data, salt: Data, rounds: Int) -> Data {
        var key = Data(count: 32)
        _ = key.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { secret in
                salt.withUnsafeBytes { salt in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         salt.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                         UInt32(rounds), out.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        return key
    }

    private static func aesCBC(_ data: Data, key: Data, iv: Data) throws -> Data {
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var length = 0
        let capacity = out.count
        let status = out.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                key.withUnsafeBytes { key in
                    iv.withUnsafeBytes { iv in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key.baseAddress, key.count,
                                iv.baseAddress, input.baseAddress, data.count, out.baseAddress, capacity, &length)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw InstallError("Apple's answer could not be decrypted (\(status)).") }
        return out.prefix(length)
    }
}
