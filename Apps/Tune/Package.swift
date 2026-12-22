// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tune",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "Tune", targets: ["Tune"])],
    targets: [
        .target(name: "Tune"),
    ]
)
