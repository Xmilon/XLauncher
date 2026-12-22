import Foundation

/// The link behind a Home Screen icon or widget. LiveContainer's own format, because its code also
/// answers these links while an IPA app is running.
enum AppLink {
    static func url(opening id: String) -> URL {
        var link = URLComponents()
        link.scheme = "livecontainer"
        link.host = "livecontainer-launch"
        link.queryItems = [URLQueryItem(name: "bundle-name", value: id)]
        return link.url!
    }

    /// The app's folder name.
    static func app(in url: URL) -> String? {
        guard url.scheme == "livecontainer", url.host == "livecontainer-launch" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "bundle-name" }?.value
    }
}
