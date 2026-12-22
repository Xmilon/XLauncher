// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Atlas",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "Atlas", targets: ["Atlas"])],
    targets: [
        .target(name: "Atlas"),
    ]
)
