import ActivityKit
import Foundation

/// What the Dynamic Island and Lock Screen show while apps are open in the switcher.
struct OpenAppsAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        struct App: Codable, Hashable {
            let name: String
            let link: URL
            /// A small JPEG, because the extension cannot read files from XLauncher's folder.
            let icon: Data?
        }
        /// A few of the open apps, always with the current one: iOS refuses Live Activity data over 4 KB.
        var apps: [App]
        var count: Int
        /// Index into apps.
        var current: Int
        /// RRGGBB
        var theme: String
    }
}
