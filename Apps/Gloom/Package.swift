// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gloom",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "Gloom", targets: ["Gloom"])],
    targets: [
        .target(name: "GloomCore", cSettings: [.unsafeFlags(["-O2"])]),
        .target(name: "Gloom", dependencies: ["GloomCore"]),
    ]
)
