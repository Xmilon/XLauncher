import Foundation

/// Finds newer .ipa files of installed apps in a folder the user picked, such as Downloads. Launcher installs them.
enum AppUpdates {
    static let folderKey = "updateFolder", failedKey = "updateFailed"

    /// The higher version wins. Same version: a file that came after the install, as builds of one's own apps often keep their number.
    static func isUpdate(_ new: [String: Any], added: Date, over old: [String: Any], installed: Date?) -> Bool {
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let a = new[key] as? String ?? "", b = old[key] as? String ?? ""
            if Version.isNewer(a, than: b) { return true }
            if Version.isNewer(b, than: a) { return false }
        }
        return installed.map { added > $0 } ?? false
    }

    /// The app's Info.plist, read without unpacking the rest: a zip lists its files at the end.
    /// shortcut: no zip64, so an .ipa over 4 GB or with over 65,535 files is not seen here; + still installs it.
    static func info(of ipa: URL, inflate: (Data) throws -> Data) -> [String: Any]? {
        guard let zip = try? Data(contentsOf: ipa, options: .alwaysMapped), zip.count >= 22 else { return nil }
        func number(_ at: Int, _ bytes: Int) -> Int? {
            guard at >= 0, at + bytes <= zip.count else { return nil }
            return (0..<bytes).reduce(0) { $0 | Int(zip[at + $1]) << (8 * $1) }
        }
        // The end record is 22 bytes, plus a comment of at most 65,535.
        guard let end = stride(from: zip.count - 22, through: max(0, zip.count - 65_557), by: -1).first(where: { number($0, 4) == 0x0605_4b50 }),
              let count = number(end + 10, 2), var at = number(end + 16, 4) else { return nil }
        for _ in 0..<count {
            guard number(at, 4) == 0x0201_4b50, let method = number(at + 10, 2), let size = number(at + 20, 4), let full = number(at + 24, 4),
                  let nameLength = number(at + 28, 2), let extra = number(at + 30, 2), let comment = number(at + 32, 2),
                  let local = number(at + 42, 4), at + 46 + nameLength <= zip.count else { return nil }
            let name = String(decoding: zip[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self).split(separator: "/", omittingEmptySubsequences: false)
            if name.count == 3, name[0] == "Payload", name[1].hasSuffix(".app"), name[2] == "Info.plist" {
                // Its size is the file's own claim, so keep it to what a real one can be.
                guard full <= 4 << 20, number(local, 4) == 0x0403_4b50, let a = number(local + 26, 2), let b = number(local + 28, 2),
                      local + 30 + a + b + size <= zip.count else { return nil }
                let start = local + 30 + a + b, packed = Data(zip[start..<(start + size)])
                guard let plist = method == 0 ? packed : try? inflate(packed) else { return nil }
                return try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
            }
            at += 46 + nameLength + extra + comment
        }
        return nil
    }
}
