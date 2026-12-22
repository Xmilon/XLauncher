// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Notes",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "Notes", targets: ["Notes"])],
    targets: [
        .target(name: "Notes"),
    ]
)
