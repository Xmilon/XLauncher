// Run from the project folder: bash check/run.sh
import Foundation

let fm = FileManager.default
let dir = fm.temporaryDirectory.appending(path: UUID().uuidString)
try fm.createDirectory(at: dir, withIntermediateDirectories: true)
func exists(_ path: String) -> Bool { fm.fileExists(atPath: dir.appending(path: path).path) }

// JSON files: an unreadable one is kept
let store = JSONFile<[String]>("list.json", folder: dir)
precondition(store.load() == nil)
try store.save(["a"])
precondition(store.load() == ["a"])
try Data("broken".utf8).write(to: dir.appending(path: "list.json"))
precondition(store.load() == nil)
let kept = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("list.json.unreadable") }
precondition(kept.count == 1)

// Installing: unpack is faked by writing the folders an .ipa would contain
func package(_ bundleID: String?, version: String, executable: String = "Main", extra: [String: Any] = [:]) -> @Sendable (URL, URL) async throws -> Void {
    var info: [String: Any] = ["CFBundleName": "App", "CFBundleExecutable": executable, "CFBundleShortVersionString": version]
    info["CFBundleIdentifier"] = bundleID
    let plist = try! PropertyListSerialization.data(fromPropertyList: info.merging(extra) { $1 }, format: .xml, options: 0)
    return { _, folder in
        let bundle = folder.appending(path: "Payload/Any.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try plist.write(to: bundle.appending(path: "Info.plist"))
        try Data(version.utf8).write(to: bundle.appending(path: "Main"))
        try Data(count: 10).write(to: bundle.appending(path: "Icon60x60@2x.png"))
        try Data(count: 20).write(to: bundle.appending(path: "Icon60x60@3x.png"))
    }
}
let ipa = dir.appending(path: "x.ipa")
let signs: @Sendable (URL, Bool) async throws -> Void = { _, _ in }
func install(_ unpack: @escaping @Sendable (URL, URL) async throws -> Void, sign: @escaping @Sendable (URL, Bool) async throws -> Void = signs) async throws -> String {
    try await IPAInstaller(documents: dir, unpack: unpack, sign: sign).install(ipa)
}
func mustFail(line: UInt = #line, _ work: () async throws -> Void) async {
    do { try await work() } catch { return }
    preconditionFailure("should have failed", line: line)
}

precondition(IPAApp.all(in: dir).isEmpty)
let icons: [String: Any] = ["CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["Icon60x60"]]]]
let id = try await install(package("com.test.app", version: "1", extra: icons), sign: { _, isNew in precondition(isNew) })
precondition(id == "com.test.app.app")
var app = IPAApp.all(in: dir)[0]
precondition(app.name == "App" && app.version == "1" && !app.needsJIT && app.containers.count == 1)
precondition(app.icon?.lastPathComponent == "Icon60x60@3x.png" && app.executable?.lastPathComponent == "Main")
precondition(fm.fileExists(atPath: app.containers[0].appending(path: "LCContainerInfo.plist").path))

// Updating keeps data and choices, and drops what described the old executable
try Data("save".utf8).write(to: app.containers[0].appending(path: "save"))
precondition(!app.isDeveloper)
try app.set("isDeveloperApp", true)
precondition(IPAApp.all(in: dir).first { $0.id == app.id }!.isDeveloper)
try app.set("isDeveloperApp", false)
try app.set("isJITNeeded", true)
try app.set("LCPatchRevision", 7)
_ = try await install(package("com.test.app", version: "2"), sign: { bundle, isNew in
    precondition(!isNew && Plist.read(bundle.appending(path: "LCAppInfo.plist"))?["LCPatchRevision"] == nil)
})
let updated = IPAApp.all(in: dir)
precondition(updated.count == 1 && updated[0].version == "2" && updated[0].needsJIT && updated[0].containers == app.containers)
precondition(fm.fileExists(atPath: app.containers[0].appending(path: "save").path))

// JIT is suggested for apps that ask for it and known emulators, and the user's choice wins; orientations come from Info.plist
let game = try await install(package("com.test.game", version: "1", extra: ["XLauncherNeedsJIT": true,
    "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait"], "UISupportedInterfaceOrientations~iphone": ["UIInterfaceOrientationLandscapeLeft"]]))
precondition(IPAApp.all(in: dir).first { $0.id == game }!.needsJIT)
precondition(IPAApp.all(in: dir).first { $0.id == game }!.orientations == ["UIInterfaceOrientationLandscapeLeft"])
try IPAApp.all(in: dir).first { $0.id == game }!.delete(sharedFolder: dir)
let emu = try await install(package("com.aoshuang.ManicEMU", version: "1"))
var emuApp = IPAApp.all(in: dir).first { $0.id == emu }!
precondition(emuApp.suggestsJIT && emuApp.needsJIT)
try emuApp.set("isJITNeeded", false)
_ = try await install(package("com.aoshuang.ManicEMU", version: "2"))
emuApp = IPAApp.all(in: dir).first { $0.id == emu }!
precondition(emuApp.suggestsJIT && !emuApp.needsJIT)
try emuApp.delete(sharedFolder: dir)
precondition(IPAApp.suggestsJIT(["CFBundleIdentifier": "org.ppsspp.ppsspp"]) && !IPAApp.suggestsJIT(["CFBundleIdentifier": "com.test.app"]))

// A failed update leaves the old version working
await mustFail { _ = try await install(package("com.test.app", version: "3"), sign: { _, _ in throw InstallError("no") }) }
precondition(IPAApp.all(in: dir).map(\.version) == ["2"])
// Broken or hostile packages
await mustFail { _ = try await install({ _, _ in }) }
await mustFail { _ = try await install(package(nil, version: "1")) }
await mustFail { _ = try await install(package("../../evil", version: "1")) }
await mustFail { _ = try await install(package("com.test.other", version: "1", executable: "../Main")) }
precondition(IPAApp.all(in: dir).count == 1)
precondition(!IPAInstaller.isSafe("") && !IPAInstaller.isSafe(".hidden") && !IPAInstaller.isSafe("a/b") && IPAInstaller.isSafe("com.a-b.c_1"))

// Finding updates: the version decides, then the build number, then which came later
let installDay = Date(timeIntervalSince1970: 1_000_000)
func newer(_ new: (String, String), _ old: (String, String), added: Date = installDay, installed: Date? = installDay) -> Bool {
    func info(_ v: (String, String)) -> [String: Any] { ["CFBundleShortVersionString": v.0, "CFBundleVersion": v.1] }
    return AppUpdates.isUpdate(info(new), added: added, over: info(old), installed: installed)
}
precondition(newer(("1.10", "1"), ("1.9", "5")) && !newer(("1.9", "9"), ("1.10", "1"), added: installDay + 1))
precondition(newer(("1.0", "2"), ("1.0", "1")) && !newer(("1.0", "1"), ("1.0", "2"), added: installDay + 1))
precondition(newer(("1.0", "1"), ("1.0", "1"), added: installDay + 1) && !newer(("1.0", "1"), ("1.0", "1")) && !newer(("1.0", "1"), ("1.0", "1"), added: installDay + 1, installed: nil))

// Reading Info.plist out of an .ipa, stored and compressed, and never crashing on a broken one
func python(_ code: String, _ arguments: [String]) throws {
    let run = Process()
    run.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    run.arguments = ["python3", "-I", "-c", code] + arguments
    try run.run()
    run.waitUntilExit()
    precondition(run.terminationStatus == 0)
}
let packed = dir.appending(path: "packed"), unpacked = dir.appending(path: "unpacked")
func inflate(_ data: Data) throws -> Data {
    try data.write(to: packed)
    try python("import sys,zlib; open(sys.argv[2],'wb').write(zlib.decompress(open(sys.argv[1],'rb').read(),-15))", [packed.path, unpacked.path])
    return try Data(contentsOf: unpacked)
}
for method in ["0", "8"] {
    let file = dir.appending(path: "update\(method).ipa")
    try python("""
        import sys,zipfile,plistlib
        z=zipfile.ZipFile(sys.argv[1],'w',int(sys.argv[2])); z.comment=b'a comment'
        z.writestr('Payload/A.app/PlugIns/B.appex/Info.plist',plistlib.dumps({'CFBundleIdentifier':'wrong'}))
        z.writestr('Payload/A.app/Info.plist',plistlib.dumps({'CFBundleIdentifier':'com.test.app','CFBundleVersion':'7'}))
        z.close()
        """, [file.path, method])
    precondition(AppUpdates.info(of: file, inflate: inflate)?["CFBundleIdentifier"] as? String == "com.test.app")
    let whole = try Data(contentsOf: file)
    for length in 0..<whole.count {
        try whole.prefix(length).write(to: ipa)
        // Without part of the comment, everything that matters is still there.
        if length < whole.count - 9 { precondition(AppUpdates.info(of: ipa, inflate: { $0 }) == nil) }
        try (whole.prefix(length) + Data([255]) + whole.dropFirst(length + 1)).write(to: ipa)
        _ = AppUpdates.info(of: ipa, inflate: { $0 })
    }
}

// Hidden and locked apps stay LiveContainer's business; data folders never point outside
try app.set("isHidden", true)
precondition(IPAApp.all(in: dir).isEmpty)
try app.set("isHidden", false)
let own = app.containers[0].lastPathComponent
try app.set("LCContainers", [["folderName": own], ["folderName": "../../Applications"], ["folderName": ".."], ["folderName": ""], ["folderName": "gone"]])
app = IPAApp.all(in: dir)[0]
precondition(app.containers.map(\.lastPathComponent) == [own, "gone"])

// Backup and restore
let data = app.containers[0], zipped = dir.appending(path: "zipped")
try fm.copyItem(at: data, to: zipped)
try Data("newer".utf8).write(to: data.appending(path: "save"))
try await AppBackup.restore(ipa, to: data) { _, folder in try FileManager.default.copyItem(at: zipped, to: folder.appending(path: "Backup")) }
let restored = try Data(contentsOf: data.appending(path: "save"))
precondition(restored == Data("save".utf8) && fm.fileExists(atPath: data.appending(path: "LCContainerInfo.plist").path))
await mustFail { try await AppBackup.restore(ipa, to: data) { _, folder in try Data().write(to: folder.appending(path: "junk")) } }
precondition(fm.fileExists(atPath: data.appending(path: "save").path))

// Permissions: nil means ask again
try AppPermissions.set("camera", true, for: id, in: dir)
try AppPermissions.set("location", false, for: id, in: dir)
precondition(AppPermissions.read(id, in: dir) == ["camera": true, "location": false])
try AppPermissions.set("camera", nil, for: id, in: dir)
precondition(AppPermissions.read(id, in: dir) == ["location": false] && AppPermissions.read("other", in: dir).isEmpty)

try app.delete(sharedFolder: dir)
precondition(AppPermissions.read(id, in: dir).isEmpty)
precondition(IPAApp.all(in: dir).isEmpty && !exists("Data/Application/\(own)"))

// Pairing files: only the kind the debugger can use
func pairing(_ keys: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: keys, format: .xml, options: 0) }
try PairingFile.check(pairing(["private_key": Data([1]), "public_key": Data([1]), "identifier": "x"]))
await mustFail { try PairingFile.check(pairing(["HostPrivateKey": Data([1])])) }
await mustFail { try PairingFile.check(Data("junk".utf8)) }

// Log, recent apps, and state saved by earlier versions
var state = try JSONDecoder().decode(LauncherState.self, from: Data(#"{"installed":["notes"],"log":[],"signed":1,"ipas":{"old.app":"Old"}}"#.utf8))
state.noteApps(["a.app": "A"])
state.noteApps(["a.app": "A"])
precondition(state.log.map(\.text) == ["Uninstalled Old", "Installed A"])
let signed = Date()
state.noteSigning(signed)
state.noteSigning(signed)
state.noteSigning(nil)
precondition(state.log.filter { $0.kind == .renewed }.count == 1)
for opened in ["a", "b", "a"] { state.noteOpened(opened) }
precondition(state.recent == ["a", "b"])
for _ in 0..<600 { state.record(.backup, "x") }
precondition(state.log.count == 500)

// Links
precondition(AppLink.app(in: AppLink.url(opening: "My Game+1.app")) == "My Game+1.app")
precondition(AppLink.app(in: URL(string: "https://example.com?bundle-name=x")!) == nil)

// Widget: the newest readable news in an app's data folders wins, and the newest of all apps is the latest
let containers = ["old", "new", "bad", "none"].map { dir.appending(path: "Containers/\($0)") }
precondition(WidgetData.news(in: containers) == nil)
for (folder, age, text) in [(containers[0], 60.0, #"{"title":"Old","text":"x"}"#), (containers[1], 30, #"{"title":"New","text":"x"}"#), (containers[2], 0, "junk")] {
    let file = folder.appending(path: WidgetData.newsFile)
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
}
let newest = WidgetData.news(in: containers)
precondition(newest?.title == "New" && newest?.date != nil)
let widget = WidgetData(expires: signed, theme: "0A84FF", apps: [
    .init(id: "a", name: "A", link: AppLink.url(opening: "a"), icon: Data([1]), news: WidgetData.news(in: [containers[0]])),
    .init(id: "b", name: "B", link: AppLink.url(opening: "b"), icon: nil, news: newest),
    .init(id: "c", name: "C", link: AppLink.url(opening: "c"), icon: nil),
])
precondition(widget.latest?.id == "b")
let decoded = try JSONDecoder().decode(WidgetData.self, from: JSONEncoder().encode(widget))
precondition(decoded == widget)

// Signing profile
let plist = """
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CreationDate</key><date>2026-12-20T10:00:00Z</date><key>ExpirationDate</key><date>2026-12-27T10:00:00Z</date>
</dict></plist>
"""
let signing = SigningInfo(profile: Data([0x30, 0x82, 0xFF]) + Data(plist.utf8) + Data([0x00, 0xFE]))
precondition(signing.map { $0.expires.timeIntervalSince($0.signed) } == 7 * 86400)
precondition(SigningInfo(profile: Data("junk".utf8)) == nil)

// The link behind a widget's app
precondition(AppLink.app(in: AppLink.url(opening: "a.app")) == "a.app")

// Theme color
precondition(ThemeColor(rawValue: "0A84FF")?.rawValue == "0A84FF")
precondition(ThemeColor(rawValue: "nope") == nil && ThemeColor(rawValue: "ZZZZZZ") == nil)
precondition(ThemeColor(red: 1.2, green: -0.1, blue: 0).rawValue == "FF0000")
precondition(ThemeColor.presets.count == 8)

try fm.removeItem(at: dir)
// The monitor: counters that start over, and interfaces that come and go
precondition(abs(Usage.busy(from: [10, 10, 80, 0], to: [20, 20, 160, 0], idle: 2) - 0.2) < 1e-9)
precondition(Usage.busy(from: [.max, 0, .max - 4, 0], to: [4, 0, 0, 0], idle: 2) == 0.5)
precondition(Usage.busy(from: [1, 1, 1, 1], to: [1, 1, 1, 1], idle: 2) == 0 && Usage.busy(from: [], to: [1], idle: 2) == 0)
precondition(Usage.rate(from: ["en0": 100, "gone": 5], to: ["en0": 300, "new": 900], seconds: 2) == 100)
precondition(Usage.rate(from: ["en0": .max], to: ["en0": 9], seconds: 1) == 10 && Usage.rate(from: ["en0": 0], to: ["en0": 9], seconds: 0) == 0)

print("ok")

// Updates: a release counts only when its tag is newer than the build's
precondition(Version.isNewer("v1.2.0", than: "v1.1.9"))
precondition(Version.isNewer("v1.10.0", than: "v1.9.3-4-gabc123"))
precondition(!Version.isNewer("v1.2.0", than: "v1.2.0-3-gabc123-dirty"))
precondition(!Version.isNewer("v1.2", than: "v1.2.0"))
precondition(Version.isNewer("v0.1.0", than: "e3b5a90-dirty")) // a build with no tag yet
precondition(!Version.isNewer("nightly", than: "v1.0.0"))
print("ok")

// Automatic renewal. check/ has no CryptoKit, so SHA-256 is written out here (FIPS 180-4).
func sha256(_ message: Data) -> Data {
    let k: [UInt32] = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
        0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70,
        0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
        0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
    var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    var bytes = [UInt8](message) + [0x80]
    while bytes.count % 64 != 56 { bytes.append(0) }
    bytes += withUnsafeBytes(of: (UInt64(message.count) * 8).bigEndian, Array.init)
    func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
    for chunk in stride(from: 0, to: bytes.count, by: 64) {
        var w = (0..<16).map { i in (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(bytes[chunk + i * 4 + $1]) } }
        for i in 16..<64 {
            let s0 = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ (w[i - 15] >> 3), s1 = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w.append(w[i - 16] &+ s0 &+ w[i - 7] &+ s1)
        }
        var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
        for i in 0..<64 {
            let t1 = hh &+ (rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)) &+ ((e & f) ^ (~e & g)) &+ k[i] &+ w[i]
            let t2 = (rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
            (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ t1, c, b, a, t1 &+ t2)
        }
        for (i, value) in [a, b, c, d, e, f, g, hh].enumerated() { h[i] = h[i] &+ value }
    }
    return Data(h.flatMap { withUnsafeBytes(of: $0.bigEndian, Array.init) })
}
precondition(sha256(Data("abc".utf8)).hex == "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
precondition(sha256(Data(repeating: 0x61, count: 1000)).hex == "41EDECE42D63E8D9BF515A9BA6932E1C20CBC9F5A5D134645ADB5DB1B9737EA3")

// Big numbers: division undoes multiplication, and powers match repeated multiplication
var seed: UInt64 = 42
func randomBig(_ words: Int) -> BigUInt {
    BigUInt(words: (0..<words).map { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed })
}
for size in [(1, 1), (5, 3), (40, 32), (64, 32), (33, 33)] {
    let x = randomBig(size.0), y = randomBig(size.1), r = randomBig(size.1) % y
    let (q, rest) = (x * y + r).quotientAndRemainder(dividingBy: y)
    precondition(q == x && rest == r)
}
let modulus = randomBig(4), base = randomBig(4) % modulus
var slow = BigUInt(1)
for _ in 0..<300 { slow = slow * base % modulus }
precondition(base.power(BigUInt(300), modulus: modulus) == slow)
precondition(BigUInt(data: Data(hex: "00ff0102")!).serialize() == Data(hex: "ff0102")! && BigUInt(5).serialize(paddedTo: 3) == Data([0, 0, 5]))

// SRP against a server written separately in Python (the vector) with the same private numbers
let srp = SRP(privateKey: Data(1...32), hash: sha256)
precondition(srp.publicKey.hex.hasPrefix("630ACDFF5D334462"))
let serverKey = Data(hex: "703525C6CD772FF02459F4AFBDA6E6A3B379FF931B4B8FCCCE4F66C051B6DC1B1510AB70F40F51E3954C09FF6DE24163566228EEDAE43C0A6BD9441E54AD604083E1D7426DBC87047C3FCBFB4C517AFBF09A73662F0AF4C100579163FB16E9E5B83292A7DA443AC62C6A4B9D406E1A09D644C87C80CC63631C1FFC8EC0220C4CBA81767A344B77DBC9CE4AFABB65C0F4FD9C6389DD9CE72E5245500D9DA00BB273FD89E76DDCF32F573A4A91E46D6249340BEAFE4075379308D71A1C243697B24C2110CC84713760E0D7CAFB4F84F2EE2FDE422DAA3261144410278A9C2C5687E60803AC589E22EAE6F55784F0F92AF1A0FA8EB62BB741D33B2B10D7E4414B2E")!
let proof = srp.proof(username: "test@example.com", passwordKey: Data(repeating: 0x11, count: 32), salt: Data(0xa0..<0xb0), serverKey: serverKey)!
precondition(proof.key.hex == "07422AA816759709529EFF2C87AC38F491288B62A1413F1EC31890ECA394B50D")
precondition(proof.m1.hex == "761CA95D19C6E031D59593C04F3B89305A5C9698FBF2087A3025FC370EC5E1E7")
precondition(proof.m2.hex == "63E6C3BC43051E5D143A07F52810C40D4FB34B111F16903B7676CAF6414A84F5")
let wrong = srp.proof(username: "test@example.com", passwordKey: Data(repeating: 0x22, count: 32), salt: Data(0xa0..<0xb0), serverKey: serverKey)!
precondition(wrong.key != proof.key && wrong.m1 != proof.m1)
precondition(srp.proof(username: "x", passwordKey: Data(), salt: Data(), serverKey: SRP.N.serialize()) == nil)

// Sign-in messages
func plist(_ data: Data) -> [String: Any] { try! PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any] }
let initBody = plist(try GrandSlam.body("init", user: "a@b.c", anisette: ["X-Apple-I-MD": "otp"], ["ps": GrandSlam.protocols, "A2k": Data([1])]))
let initRequest = initBody["Request"] as! [String: Any]
precondition(initRequest["o"] as? String == "init" && initRequest["u"] as? String == "a@b.c" && initRequest["A2k"] as? Data == Data([1]))
precondition((initRequest["cpd"] as! [String: Any])["capp"] as? String == "Xcode")
precondition((initRequest["cpd"] as! [String: Any])["X-Apple-I-MD"] as? String == "otp" && (initBody["Header"] as! [String: Any])["Version"] as? String == "1.0.1")
func answer(_ response: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: ["Response": response], format: .xml, options: 0) }
let answered = try GrandSlam.response(answer(["Status": ["ec": 0, "au": "trustedDeviceSecondaryAuth"], "sp": "s2k"]))
precondition(answered["sp"] as? String == "s2k" && GrandSlam.secondFactor(answered) == "trustedDeviceSecondaryAuth")
precondition(GrandSlam.secondFactor(["Status": ["au": "repair"]]) == nil)
do { _ = try GrandSlam.response(answer(["Status": ["ec": "-22406", "em": "Wrong password"]])); preconditionFailure() } catch let error as GrandSlam.Failure {
    precondition(error.code == -22406 && error.message == "Wrong password")
}
await mustFail { _ = try GrandSlam.response(Data("junk".utf8)) }
precondition(GrandSlam.transcript(selected: "s2k", spd: Data([9]), sc: nil) == Data("s2k,s2k_fo||s2k|".utf8) + Data([1, 0, 0, 0, 9]) + Data("||".utf8))
let identityDefaults = UserDefaults(suiteName: "check-\(UUID())")!
precondition(ClientIdentity.current(identityDefaults) == .standard && !ClientIdentity.standard.clientInfo.contains("macOS;"))
identityDefaults.set("text/x-xml-plist", forKey: ClientIdentity.contentTypeKey)
identityDefaults.set("  ", forKey: ClientIdentity.userAgentKey)
precondition(ClientIdentity.current(identityDefaults).contentType == "text/x-xml-plist" && ClientIdentity.current(identityDefaults).userAgent == ClientIdentity.standard.userAgent)

// Developer services: requests, answers and the choices renewal makes
let services = DeveloperServices(session: .init(adsid: "ds", token: "tk", expiry: .now), team: "TEAM") { [:] }
let deviceRequest = try services.request("ios/addDevice.action", ["deviceNumber": "U1", "DTDK_Platform": "ios"], anisette: ["X-Apple-I-MD": "otp"])
precondition(deviceRequest.url?.absoluteString == "https://developerservices2.apple.com/services/QH65B2/ios/addDevice.action?clientId=XABBG36SBA")
let deviceBody = plist(deviceRequest.httpBody!)
precondition(deviceBody["teamId"] as? String == "TEAM" && deviceBody["deviceNumber"] as? String == "U1" && deviceBody["protocolVersion"] as? String == "QH65B2")
precondition(deviceRequest.value(forHTTPHeaderField: "X-Apple-GS-Token") == "tk" && deviceRequest.value(forHTTPHeaderField: "X-Apple-I-MD") == "otp")
func json(_ data: Data?) -> [String: Any] { try! JSONSerialization.jsonObject(with: data!) as! [String: Any] }
let listRequest = try services.jsonRequest("GET", "profiles", ["filter[name]": "XTL profile A1"], body: nil, anisette: [:])
precondition(listRequest.url?.absoluteString == "https://developerservices2.apple.com/services/v1/profiles" && listRequest.httpMethod == "POST")
precondition(listRequest.value(forHTTPHeaderField: "X-HTTP-Method-Override") == "GET" && json(listRequest.httpBody)["urlEncodedQueryParams"] as? String == "filter%5Bname%5D=XTL%20profile%20A1&teamId=TEAM")
let newRequest = try services.jsonRequest("POST", "profiles", [:], body: ["type": "profiles", "attributes": ["name": "x"]], anisette: [:])
let newAttributes = (json(newRequest.httpBody)["data"] as! [String: Any])["attributes"] as! [String: Any]
precondition(newAttributes["teamId"] as? String == "TEAM" && newAttributes["name"] as? String == "x" && newRequest.value(forHTTPHeaderField: "X-HTTP-Method-Override") == nil)
let jsonIDs = try DeveloperServices.jsonAnswer(Data(#"{"data":[{"id":"A1","attributes":{"identifier":"com.x.app"}},{"id":"A2","attributes":{"identifier":"com.x.app.Widget"}},{"id":"A3"}]}"#.utf8), status: 200)
let made = try DeveloperServices.jsonAnswer(Data(#"{"data":{"id":"P","attributes":{"profileContent":"Aw=="}}}"#.utf8), status: 201)
let deleted = try DeveloperServices.jsonAnswer(Data(), status: 204)
precondition(DeveloperServices.profile(made) == Data([3]) && deleted.isEmpty)
do { _ = try DeveloperServices.jsonAnswer(Data(#"{"errors":[{"detail":"There are no current IOS devices"}]}"#.utf8), status: 409); preconditionFailure() } catch let error as DeveloperServices.Failure {
    precondition(error.code == 409 && error.message.contains("no current IOS devices") && !error.sessionExpired)
}
do { _ = try DeveloperServices.jsonAnswer(Data("<html>".utf8), status: 200); preconditionFailure() } catch is DeveloperServices.Failure {}
func servicesAnswer(_ keys: [String: Any]) throws -> [String: Any] {
    try DeveloperServices.answer(PropertyListSerialization.data(fromPropertyList: keys, format: .xml, options: 0), status: 200)
}
let listed = try servicesAnswer(["resultCode": 0, "teams": [["teamId": "T1", "name": "Me"]], "devices": [["deviceId": "D1", "deviceNumber": "UDID1", "name": "iPhone"]],
    "certificates": [["certificateId": "C1", "serialNumber": "0A1B", "certContent": Data([7]), "name": "dev"], ["serialNum": "FF"]]])
precondition(DeveloperServices.teams(listed) == [.init(id: "T1", name: "Me")] && DeveloperServices.devices(listed) == [.init(id: "D1", udid: "UDID1", name: "iPhone")])
let certificates = DeveloperServices.certificates(listed)
precondition(certificates.count == 2 && certificates[0].id == "C1" && DeveloperServices.appIDs(jsonIDs).count == 2)
precondition(DeveloperServices.certificate(certificates, der: Data([7]), serial: "nope")?.name == "dev")
precondition(DeveloperServices.certificate(certificates, der: Data([8]), serial: "00ff")?.serial == "FF")
precondition(DeveloperServices.certificate(certificates, der: Data([8]), serial: "AB") == nil && DeveloperServices.sameSerial("0a1b", "A1B"))
do { _ = try servicesAnswer(["resultCode": 8201, "userString": "No such App ID"]); preconditionFailure() } catch let error as DeveloperServices.Failure {
    precondition(error.code == 8201 && error.message == "No such App ID" && !error.sessionExpired)
}
do { _ = try DeveloperServices.answer(Data(), status: 401); preconditionFailure() } catch let error as DeveloperServices.Failure { precondition(error.sessionExpired) }
let mapped = try DeveloperServices.appIDs(for: ["com.x.app", "com.x.app.Widget"], in: DeveloperServices.appIDs(jsonIDs))
precondition(mapped["com.x.app.Widget"]?.id == "A2")
await mustFail { _ = try DeveloperServices.appIDs(for: ["com.x.app.LiveProcess"], in: DeveloperServices.appIDs(jsonIDs)) }
precondition(DeveloperServices.missingDevices(["udid1", "UDID2"], team: [.init(id: "D1", udid: "UDID1", name: "")]) == ["UDID2"])

// When to renew: under 2 days left, at most once a day
let renewal = SigningInfo(profile: Data(plist.utf8))!
let day = 86400.0
precondition(!renewal.needsRenewal(now: renewal.expires - 3 * day, lastTry: nil))
precondition(renewal.needsRenewal(now: renewal.expires - day, lastTry: nil))
precondition(!renewal.needsRenewal(now: renewal.expires - day, lastTry: renewal.expires - 1.5 * day))
precondition(renewal.needsRenewal(now: renewal.expires - day, lastTry: renewal.expires - 2.5 * day))

try fm.createDirectory(at: dir, withIntermediateDirectories: true)
// Tweaks: a .deb goes in, a library that finds everything inside XLauncher comes out
func word(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
func library(loads: [String], cpu: Int = 0x0100_000c, room: Int = 1024) -> Data {
    var commands = Data()
    for path in loads {
        var text = Data(path.utf8) + [0]
        text.append(Data(count: (8 - text.count % 8) % 8))
        commands += word(0xc) + word(24 + text.count) + word(24) + Data(count: 12) + text
    }
    let size = 72 + 80 + commands.count
    let segment: [Data] = [word(0x19), word(152), Data(count: 56), word(1), Data(count: 4 + 48), word(32 + size + room), Data(count: 28)]
    let header: [Data] = [word(0xfeed_facf), word(cpu), word(0), word(6), word(loads.count + 1), word(size), Data(count: 8)]
    return Data((header + segment + [commands, Data(count: room), Data("code".utf8)]).joined())
}
func ar(_ members: [(String, Data)]) -> Data {
    members.reduce(Data("!<arch>\n".utf8)) { file, member in
        func pad(_ text: String, _ length: Int) -> String { text.padding(toLength: length, withPad: " ", startingAt: 0) }
        let header = pad(member.0, 16) + pad("0", 12) + pad("0", 6) + pad("0", 6) + pad("100644", 8) + pad("\(member.1.count)", 10) + "`\n"
        return file + Data(header.utf8) + member.1 + Data(count: member.1.count % 2)
    }
}
let old = library(loads: ["/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", "/usr/lib/libobjc.A.dylib", "/var/jb/usr/lib/libextra.dylib", "/usr/lib/libhelper.dylib", "/Library/Frameworks/Other.framework/Other"])
let (ready, missing) = try MachO.prepared(old, own: ["libextra.dylib"])
precondition(missing == ["Other"] && ready.count == old.count && ready.suffix(4) == Data("code".utf8)) // system-looking paths are not reported
let strings = String(decoding: ready, as: UTF8.self)
for path in ["@rpath/CydiaSubstrate.framework/CydiaSubstrate", "/usr/lib/libobjc.A.dylib", "@rpath/libextra.dylib", "@loader_path", "@executable_path/../../Frameworks"] { precondition(strings.contains(path + "\0"), path) }
precondition(!strings.contains("/var/jb") && !strings.contains("/Library/Frameworks/CydiaSubstrate"))
let (again, _) = try MachO.prepared(ready, own: ["libextra.dylib"])
precondition(again == ready) // doing it twice changes nothing
await mustFail { _ = try MachO.prepared(library(loads: [], cpu: 0x0100_0007), own: []) }
await mustFail { _ = try MachO.prepared(library(loads: ["/a"], room: 8), own: []) }
await mustFail { _ = try MachO.prepared(old.prefix(200), own: []) }
await mustFail { _ = try Deb.members(of: Data("hello".utf8)) }
await mustFail { _ = try Deb.members(of: ar([("../x", Data())])) }

nonisolated(unsafe) var signedTweaks: [String] = []
let tweaks = Tweaks(documents: dir, unpack: { archive, folder in // the "tar" is a plist of paths and contents
    for (path, data) in try PropertyListSerialization.propertyList(from: Data(contentsOf: archive), format: nil) as! [String: Data] {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}, sign: { signedTweaks.append($0.lastPathComponent) })
func tar(_ files: [String: Data]) -> Data { try! PropertyListSerialization.data(fromPropertyList: files, format: .binary, options: 0) }
let filter = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.test.app"]]], format: .xml, options: 0)
func deb(_ control: String, _ files: [String: Data]) throws -> URL {
    let file = dir.appending(path: "x.deb")
    try ar([("debian-binary", Data("2.0\n".utf8)), ("control.tar.gz", tar(["control": Data(control.utf8)])), ("data.tar.xz", tar(files))]).write(to: file)
    return file
}
let place = "var/jb/Library/MobileSubstrate/DynamicLibraries/"
let (tweak, needs) = try await tweaks.install(deb("Package: com.me.tweak\nName: My Tweak\nVersion: 1.0\nAuthor: Me <me@example.com>\nDescription: Short\n long\n", [place + "My.dylib": old, place + "My.plist": filter]), for: "a.app")
precondition(tweak == Tweak(id: "com.me.tweak", name: "My Tweak", version: "1.0", author: "Me", about: "Short", apps: ["com.test.app"]) && needs == ["Other", "libextra.dylib"] && signedTweaks == ["My.dylib"])
precondition(tweaks.all(for: "a.app") == [tweak] && exists("Tweaks/a.app/com.me.tweak/My.dylib"))
try tweaks.set("com.me.tweak", on: false, for: "a.app")
precondition(!tweaks.all(for: "a.app")[0].isOn && exists("Tweaks/a.app/com.me.tweak.disabled/My.dylib"))
try tweaks.repair("a.app") { _ in false }
precondition(signedTweaks.count == 1) // one that is off is left alone
_ = try await tweaks.install(deb("Package: com.me.tweak\nVersion: 2.0", [place + "My.dylib": old]), for: "a.app") // an update turns it on again
precondition(tweaks.all(for: "a.app").map(\.version) == ["2.0"] && tweaks.all(for: "a.app")[0].isOn && !exists("Tweaks/a.app/com.me.tweak.disabled"))
let tweakLog = TweakLog()
do { _ = try await tweaks.install(deb("Package: com.me.empty", ["etc/readme": Data()]), for: "a.app", log: tweakLog); preconditionFailure() } catch {}
precondition(tweakLog.lines.contains { $0.contains("etc/readme") } && tweaks.all(for: "a.app").count == 1)
await mustFail { _ = try await tweaks.install(deb("Package: ../../x", [place + "My.dylib": old]), for: "a.app") }
try tweaks.remove("com.me.tweak", from: "a.app")
precondition(tweaks.all(for: "a.app").isEmpty)
print("ok")
