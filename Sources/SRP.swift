import Foundation

/// Apple's sign-in proves the password without sending it: SRP-6a with RFC 5054's 2048-bit group and SHA-256,
/// in Apple's variant, which leaves the user name out of x and pads only some numbers.
/// Ported from xtool's SRPClient (MIT, Copyright (c) 2020 Kabir Oberai). The hash comes from outside, so this
/// also compiles on the PC for check/, where there is no CryptoKit.
struct SRP {
    static let N = BigUInt(data: Data(hex: """
        AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310D\
        CD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF74\
        7359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D\
        5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6\
        94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73
        """)!)
    static let g = BigUInt(2)

    struct Proof {
        /// Sent to Apple.
        let m1: Data
        /// What Apple must answer, which shows it knew the password too.
        let m2: Data
        /// The shared key; Apple encrypts the account's tokens with keys made from it.
        let key: Data
    }

    let hash: (Data) -> Data
    private let a: BigUInt
    let publicKey: Data

    /// privateKey: 32 random bytes.
    init(privateKey: Data, hash: @escaping (Data) -> Data) {
        self.hash = hash
        a = BigUInt(data: privateKey)
        publicKey = Self.g.power(a, modulus: Self.N).serialize()
    }

    /// passwordKey: PBKDF2 of the password's SHA-256, with the salt and rounds Apple sent. Nil for a broken server key.
    func proof(username: String, passwordKey: Data, salt: Data, serverKey: Data) -> Proof? {
        let (N, g) = (Self.N, Self.g)
        let B = BigUInt(data: serverKey)
        guard !(B % N).isZero else { return nil }
        let x = BigUInt(data: hash(salt + hash(Data(":".utf8) + passwordKey)))
        let u = hashPadded(BigUInt(data: publicKey), B), k = hashPadded(N, g)
        let kgx = (k * g.power(x, modulus: N)) % N
        let S = ((B % N + N - kgx) % N).power(a + u * x, modulus: N)
        let key = hash(S.serialize())
        let xor = Data(zip(hash(N.serialize()), hash(g.serialize(paddedTo: 256))).map { $0 ^ $1 })
        let m1 = hash(xor + hash(Data(username.utf8)) + salt + publicKey + serverKey + key)
        return Proof(m1: m1, m2: hash(publicKey + m1 + key), key: key)
    }

    private func hashPadded(_ x: BigUInt, _ y: BigUInt) -> BigUInt {
        BigUInt(data: hash(x.serialize(paddedTo: 256) + y.serialize(paddedTo: 256)))
    }
}

extension Data {
    /// Hex digits, with any whitespace or backslash-newline between them.
    init?(hex: String) {
        let digits = hex.filter(\.isHexDigit)
        guard digits.count % 2 == 0 else { return nil }
        var bytes = [UInt8](), index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            bytes.append(UInt8(digits[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }

    var hex: String { map { String(format: "%02X", $0) }.joined() }
}
