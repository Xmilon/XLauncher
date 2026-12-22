import Foundation

/// iOS does not let an app add Home Screen icons itself. A configuration profile can, after the user
/// approves it. All icons share one profile, so installing it again replaces the whole set.
enum HomeScreenProfile {
    struct Icon {
        let id: String
        let name: String
        let url: URL
        let png: Data
    }

    /// As Settings shows it.
    static let name = "XLauncher icons"

    static func make(icons: [Icon], bundleID: String) throws -> Data {
        let clips: [[String: Any]] = icons.map { icon in
            [
                "PayloadType": "com.apple.webClip.managed",
                "PayloadIdentifier": "\(bundleID).icons.\(icon.id)",
                "PayloadUUID": UUID().uuidString,
                "PayloadVersion": 1,
                "PayloadDisplayName": icon.name,
                "Label": icon.name,
                "Icon": icon.png,
                "URL": icon.url.absoluteString,
                "FullScreen": true,
                "IgnoreManifestScope": true,
                "IsRemovable": true,
            ]
        }
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadIdentifier": "\(bundleID).icons",
            "PayloadUUID": UUID().uuidString,
            "PayloadVersion": 1,
            "PayloadDisplayName": name,
            "PayloadDescription": "Adds Home Screen icons for the apps in XLauncher. Remove this profile to remove them all.",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": clips,
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}
