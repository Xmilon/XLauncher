import Foundation

/// A .deb with code that changes an app. LiveContainer loads everything in Documents/Tweaks/<LCTweakFolder> into the app;
/// each tweak gets a folder of its own there: Tweaks/<app>/<package>, or <package>.disabled while it is off.
struct Tweak: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let version: String
    let author: String
    let about: String
    /// Bundle IDs it says it is for. Empty when it does not say.
    let apps: [String]
    /// Not in the file: the folder's name says it.
    var isOn = true

    private enum CodingKeys: CodingKey { case id, name, version, author, about, apps }
}

struct Tweaks: Sendable {
    var documents = documentsFolder
    let unpack: @Sendable (_ archive: URL, _ folder: URL) async throws -> Void
    let sign: @Sendable (_ library: URL) throws -> Void

    static let info = "tweak.json", off = ".disabled"
    static let key = "LCTweakFolder"

    func folder(of app: String) -> URL { documents.appending(path: "Tweaks").appending(path: app) }

    func all(for app: String) -> [Tweak] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder(of: app), includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: Self.info)), var tweak = try? JSONDecoder().decode(Tweak.self, from: data) else { return nil }
            tweak.isOn = !folder.lastPathComponent.hasSuffix(Self.off)
            return tweak
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Returns the tweak and what it needs but did not bring. A tweak that is there already is replaced.
    func install(_ deb: URL, for app: String, log: TweakLog = TweakLog()) async throws -> (Tweak, missing: [String]) {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "Tweak-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let members = try Deb.members(of: Data(contentsOf: deb, options: .mappedIfSafe))
        log.note("Parts: " + members.map { "\($0.name) (\($0.data.count) bytes)" }.joined(separator: ", "))
        for part in ["control", "data"] {
            guard let member = members.first(where: { $0.name.hasPrefix(part + ".tar") }) else { throw InstallError("This is not a tweak (.deb) file.") }
            let archive = staging.appending(path: member.name), folder = staging.appending(path: part)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try member.data.write(to: archive)
            try await unpack(archive, folder)
        }
        guard let control = try? String(contentsOf: staging.appending(path: "control/control"), encoding: .utf8),
              case let fields = Deb.fields(control), let id = fields["Package"], IPAInstaller.isSafe(id), !id.hasSuffix(Self.off) else {
            throw InstallError("This .deb is damaged, or packed in a way iOS cannot read (zstd).")
        }

        log.note(control.trimmingCharacters(in: .whitespacesAndNewlines))
        let made = staging.appending(path: "made")
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        let bundles = try collect(from: staging.appending(path: "data"), into: made)
        let binaries = try Self.binaries(in: made)
        log.note("Made for: \(bundles.isEmpty ? "not said" : bundles.sorted().joined(separator: ", ")). Libraries: \(binaries.map(\.lastPathComponent).joined(separator: ", "))")
        if binaries.isEmpty {
            let files = FileManager.default.enumerator(atPath: staging.appending(path: "data").path)?.compactMap { $0 as? String } ?? []
            log.note("Files in it: " + files.prefix(40).joined(separator: ", "))
        }
        guard binaries.contains(where: { $0.pathExtension == "dylib" }) else { throw InstallError("This .deb has no tweak in it.") }
        let own = Set(binaries.map { Self.name(of: $0.path) })
        var missing: Set<String> = []
        for binary in binaries {
            log.note("Preparing \(binary.lastPathComponent)")
            let (data, needs) = try MachO.prepared(Data(contentsOf: binary), own: own)
            if !needs.isEmpty { log.note("Not in the file: " + needs.sorted().joined(separator: ", ")) }
            missing.formUnion(needs)
            try data.write(to: binary)
            try sign(binary)
            log.note("Signed \(binary.lastPathComponent)")
        }

        let tweak = Tweak(id: id, name: fields["Name"] ?? id, version: fields["Version"] ?? "?", author: Self.person(fields["Author"] ?? fields["Maintainer"] ?? ""),
                          about: fields["Description"] ?? "", apps: bundles.sorted())
        try JSONEncoder().encode(tweak).write(to: made.appending(path: Self.info))
        let target = folder(of: app).appending(path: id)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try remove(id, from: app)
        try fm.moveItem(at: made, to: target)
        return (tweak, missing.sorted())
    }

    func remove(_ id: String, from app: String) throws {
        for folder in places(id, app) where FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func set(_ id: String, on: Bool, for app: String) throws {
        let places = places(id, app)
        let (from, to) = on ? (places[1], places[0]) : (places[0], places[1])
        if FileManager.default.fileExists(atPath: from.path) { try FileManager.default.moveItem(at: from, to: to) }
    }

    func removeAll(from app: String) { try? FileManager.default.removeItem(at: folder(of: app)) }

    /// Signs again what iOS no longer accepts, such as after the certificate changed.
    func repair(_ app: String, isSigned: (URL) -> Bool) throws {
        for tweak in all(for: app) where tweak.isOn {
            for binary in try Self.binaries(in: folder(of: app).appending(path: tweak.id)) where !isSigned(binary) { try sign(binary) }
        }
    }

    private func places(_ id: String, _ app: String) -> [URL] {
        guard IPAInstaller.isSafe(id), IPAInstaller.isSafe(app) else { return [] }
        return ["", Self.off].map { folder(of: app).appending(path: id + $0) }
    }

    /// Copies what an app can use, and returns the bundle IDs in the filters. Links are left out: they could lead anywhere.
    private func collect(from data: URL, into made: URL) throws -> Set<String> {
        let fm = FileManager.default
        var bundles: Set<String> = []
        for root in [data, data.appending(path: "var/jb")] {
            for (path, kinds) in [("Library/MobileSubstrate/DynamicLibraries", ["dylib", "plist", "bundle"]), ("usr/lib/TweakInject", ["dylib", "plist", "bundle"]),
                                  ("usr/lib", ["dylib"]), ("Library/Frameworks", ["framework"]), ("Library/Application Support", ["bundle"])] {
                let items = (try? fm.contentsOfDirectory(at: root.appending(path: path), includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
                for item in items where kinds.contains(item.pathExtension) && (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true {
                    if item.pathExtension == "plist" {
                        let filter = Plist.read(item)?["Filter"] as? [String: Any]
                        bundles.formUnion(filter?["Bundles"] as? [String] ?? [])
                    } else if Self.name(of: item.path) != "CydiaSubstrate", !fm.fileExists(atPath: made.appending(path: item.lastPathComponent).path) {
                        try fm.copyItem(at: item, to: made.appending(path: item.lastPathComponent))
                    }
                }
            }
        }
        let links = fm.enumerator(at: made, includingPropertiesForKeys: [.isSymbolicLinkKey])
        for case let file as URL in links ?? .init() where (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { try fm.removeItem(at: file) }
        return bundles
    }

    /// The libraries that LiveContainer loads: every .dylib, and the executable of every framework.
    static func binaries(in folder: URL) throws -> [URL] {
        var found: [URL] = []
        for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) {
            if item.pathExtension == "framework" {
                let name = Plist.read(item.appending(path: "Info.plist"))?["CFBundleExecutable"] as? String ?? item.deletingPathExtension().lastPathComponent
                let file = item.appending(path: name)
                if !name.contains("/"), FileManager.default.fileExists(atPath: file.path) { found.append(file) }
            } else if item.pathExtension == "dylib" { found.append(item) } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                found += try binaries(in: item)
            }
        }
        return found
    }

    /// A library's name in the way others ask for it: Foo.framework/Foo and libfoo.dylib.
    static func name(of path: String) -> String {
        let parts = path.split(separator: "/")
        if let framework = parts.last(where: { $0.hasSuffix(".framework") }) { return String(framework.dropLast(10)) }
        return parts.last.map(String.init) ?? path
    }

    /// "Me <me@example.com>" without the address.
    private static func person(_ text: String) -> String { (text.split(separator: "<").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces) }
}

/// What happened, step by step, for when it goes wrong.
final class TweakLog: @unchecked Sendable { // used by one task at a time
    private(set) var lines: [String] = []
    func note(_ line: String) { lines.append(line) }
}

/// Debian's package format: an ar archive with two tar files.
enum Deb {
    static func members(of data: Data) throws -> [(name: String, data: Data)] {
        guard data.starts(with: Data("!<arch>\n".utf8)) else { throw InstallError("This is not a tweak (.deb) file.") }
        var members: [(String, Data)] = [], at = data.startIndex + 8
        while at + 60 <= data.endIndex {
            func field(_ start: Int, _ length: Int) -> String { String(decoding: data[at + start ..< at + start + length], as: UTF8.self).trimmingCharacters(in: .whitespaces) }
            guard let size = Int(field(48, 10)), size >= 0, size <= data.endIndex - at - 60 else { throw InstallError("This .deb is damaged.") }
            var name = field(0, 16)
            if name.hasSuffix("/") { name.removeLast() }
            if name.contains("/") || name.hasPrefix(".") { throw InstallError("This .deb is damaged.") } // it becomes a file name
            members.append((name, data[at + 60 ..< at + 60 + size]))
            at += 60 + size + size % 2
        }
        return members
    }

    /// "Name: value" lines. A longer description goes on in lines that start with a space: only its first line counts.
    static func fields(_ control: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in control.split(whereSeparator: \.isNewline) where !line.hasPrefix(" ") && !line.hasPrefix("\t") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { fields[String(line[..<colon])] = value }
        }
        return fields
    }
}

/// Makes a library from a jailbroken iPhone load inside an app: only its arm64 part, and libraries looked for where they are here.
enum MachO {
    private static let arm64: UInt32 = 0x0100_000c
    private static let substrate = "@rpath/CydiaSubstrate.framework/CydiaSubstrate" // XLauncher has it, and LiveContainer loads it first

    static func prepared(_ file: Data, own: Set<String>) throws -> (Data, missing: Set<String>) {
        let damaged = InstallError("A library in this .deb is damaged.")
        var data = try thin(Data(file)), missing: Set<String> = []
        func word(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= data.count else { throw damaged }
            return Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }.littleEndian)
        }
        func bytes(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func text(_ at: Int, _ end: Int) throws -> String {
            guard at >= 0, at < end, end <= data.count else { throw damaged }
            return String(decoding: data[at ..< end].prefix { $0 != 0 }, as: UTF8.self)
        }
        /// A command that ends in a string: its kind, what stands between, and the string filled up to 8 bytes.
        func command(_ kind: Int, _ middle: Data, _ string: String) -> Data {
            var tail = middle + Data(string.utf8) + [0]
            tail.append(Data(count: (8 - (tail.count + 8) % 8) % 8))
            return bytes(kind) + bytes(tail.count + 8) + tail
        }

        let count = try word(16), size = try word(20)
        var at = 32, room = data.count, kept = Data(), commands = 0, paths: Set<String> = []
        for _ in 0 ..< count {
            let kind = try word(at), length = try word(at + 4)
            guard length >= 8, at + length <= 32 + size, at + length <= data.count else { throw damaged }
            var new = Data(data[at ..< at + length])
            switch kind {
            case 0xc, 0x8000_0018, 0x8000_001f: // LC_LOAD_DYLIB, weak, reexport
                let old = try text(at + word(at + 8), at + length), name = Tweaks.name(of: old)
                var path = old
                if ["CydiaSubstrate", "libsubstrate.dylib", "libellekit.dylib", "libsubstitute.dylib"].contains(name) { path = substrate }
                else if own.contains(name) { path = old.contains(".framework/") ? "@rpath/\(name).framework/\(name)" : "@rpath/\(name)" }
                else if name.hasPrefix("libswift"), old.hasPrefix("@") { path = "/usr/lib/swift/" + name }
                else if !old.hasPrefix("/usr/lib/"), !old.hasPrefix("/System/"), kind != 0x8000_0018 { missing.insert(name) }
                if path != old { new = command(kind, Data(data[at + 8 ..< at + 24]), path) }
            case 0x8000_001c: paths.insert(try text(at + word(at + 8), at + length)) // LC_RPATH
            case 0x19: // LC_SEGMENT_64: the commands must end before the first section's contents
                guard length >= 72 else { throw damaged }
                for section in 0 ..< (try word(at + 64)) {
                    let start = at + 72 + section * 80
                    guard start + 80 <= at + length else { throw damaged }
                    let offset = try word(start + 48)
                    if offset > 0 { room = min(room, offset) }
                }
            default: break
            }
            kept.append(new)
            commands += 1
            at += length
        }
        // Next to itself, then XLauncher's own libraries: from the app and from its helper process.
        for path in ["@loader_path", "@loader_path/..", "@executable_path/Frameworks", "@executable_path/../../Frameworks"] where !paths.contains(path) {
            kept.append(command(0x8000_001c, bytes(12), path))
            commands += 1
        }
        guard 32 + kept.count <= room else { throw InstallError("This tweak has no room for the changes it needs to run here.") }
        data.replaceSubrange(16 ..< 24, with: bytes(commands) + bytes(kept.count))
        kept.append(Data(count: max(0, size - kept.count))) // nothing of the old ones stays behind
        data.replaceSubrange(32 ..< 32 + kept.count, with: kept)
        return (data, missing)
    }

    /// The arm64 part of a file for several processors. Apps cannot load arm64e, which jailbreaks also use.
    private static func thin(_ file: Data) throws -> Data {
        func big(_ at: Int) -> Int { at + 4 <= file.count ? Int(file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }.bigEndian) : 0 }
        func little(_ data: Data, _ at: Int) -> UInt32 { at + 4 <= data.count ? data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }.littleEndian : 0 }
        var slices = [file]
        if big(0) == 0xcafe_babe {
            slices = (0 ..< min(big(4), 16)).compactMap { index in
                let offset = big(8 + index * 20 + 8), size = big(8 + index * 20 + 12)
                return offset + size <= file.count ? Data(file[offset ..< offset + size]) : nil
            }
        }
        guard let slice = slices.first(where: { little($0, 0) == 0xfeed_facf && little($0, 4) == arm64 && little($0, 8) & 0xff_ffff != 2 }) else {
            throw InstallError("This tweak is only for jailbroken iPhones: it has no arm64 version.")
        }
        return slice
    }
}
