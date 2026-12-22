import Foundation

/// What XLauncher hands to its widgets.
struct WidgetData: Codable, Equatable {
    struct App: Codable, Equatable {
        /// Folder name, such as Game.app.
        let id: String
        let name: String
        let link: URL
        let icon: Data?
        var news: News?
    }
    /// Written by one of our own apps. See Guest/Widget.m.
    struct News: Codable, Equatable {
        let title: String
        let text: String
        var date: Date?
    }

    var expires: Date?
    /// RRGGBB
    var theme: String
    /// All apps, the last opened first.
    var apps: [App]

    var latest: App? { apps.filter { $0.news != nil }.max { ($0.news?.date ?? .distantPast) < ($1.news?.date ?? .distantPast) } }

    /// The file an app writes its news to, in its own data folder.
    static let newsFile = "Library/XLauncher-widget.json"

    /// The newest readable news in the app's data folders.
    static func news(in containers: [URL]) -> News? {
        containers.compactMap { folder -> News? in
            let file = folder.appending(path: newsFile)
            guard var news = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(News.self, from: $0) }) else { return nil }
            news.date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return news
        }.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
}
