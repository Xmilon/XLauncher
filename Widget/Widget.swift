import AppIntents
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    let date: Date
    let data: WidgetData?
    /// Folder names of the apps chosen for this widget. Empty: the last opened.
    var chosen: [String] = []
}

/// XLauncher's current data if it is running, else what it sent last time.
enum Store {
    private static let saved = URL.libraryDirectory.appending(path: "widget.json")

    static func load() async -> WidgetData? {
        if let data = await WidgetChannel.fetch(), (try? JSONDecoder().decode(WidgetData.self, from: data)) != nil { try? data.write(to: saved, options: .atomic) }
        return (try? Data(contentsOf: saved)).flatMap { try? JSONDecoder().decode(WidgetData.self, from: $0) }
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, data: nil) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { Task { completion(Entry(date: .now, data: await Store.load())) } }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task { completion(Timeline(entries: [Entry(date: .now, data: await Store.load())], policy: .after(.now.addingTimeInterval(1800)))) }
    }
}

/// XLauncher's theme color.
private func gradient(_ data: WidgetData?) -> LinearGradient {
    let color = data.flatMap { ThemeColor(rawValue: $0.theme) } ?? .standard
    let theme = Color(red: color.red, green: color.green, blue: color.blue)
    return LinearGradient(colors: [theme, theme.mix(with: .black, by: 0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The app's icon, or its first letter when XLauncher sent none.
private struct Icon: View {
    let app: WidgetData.App
    let size: CGFloat

    var body: some View {
        Group {
            // Desaturated, not a flat tint, on a tinted Home Screen.
            if let image = app.icon.flatMap(UIImage.init(data:)) { Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated) } else {
                Text(app.name.prefix(1).uppercased()).font(.system(size: size * 0.5, weight: .bold)).frame(width: size, height: size).background(.white.opacity(0.25))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.23))
    }
}

struct WidgetView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            countdown
            if family != .systemSmall { apps }
            if family != .systemMedium { content }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) { gradient(entry.data) }
    }

    @ViewBuilder private var countdown: some View {
        if let expires = entry.data?.expires {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                if expires > entry.date { Text(expires, style: .relative).lineLimit(1) } else { Text("Renew XLauncher") }
            }
            .font(.subheadline.bold())
        } else { Text("Open XLauncher once").font(.subheadline.bold()) }
    }

    private var apps: some View {
        HStack(spacing: 14) {
            ForEach((entry.data?.apps ?? []).prefix(4), id: \.id) { app in
                Link(destination: app.link) {
                    VStack(spacing: 4) {
                        Icon(app: app, size: 48)
                        Text(app.name).font(.caption2).lineLimit(1)
                    }
                    .frame(maxWidth: 64)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let app = entry.data?.latest, let news = app.news {
            Link(destination: app.link) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(news.title).font(.headline).lineLimit(1)
                    Text(news.text).font(.caption).opacity(0.85).lineLimit(family == .systemLarge ? 6 : 3)
                }
            }
        }
    }
}

// MARK: Widgets for chosen apps

struct AppChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "App"
    static let defaultQuery = AppQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AppChoice] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [AppChoice] {
        (await Store.load()?.apps ?? []).map { AppChoice(id: $0.id, name: $0.name) }
    }
}

// Widget/Metadata.appintents describes these two for iOS, as Xcode would. Keep it in step with any change here.
struct ChooseApp: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose an app"
    @Parameter(title: "App") var app: AppChoice?
}

struct ChooseApps: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose apps"
    @Parameter(title: "First app") var first: AppChoice?
    @Parameter(title: "Second app") var second: AppChoice?
    @Parameter(title: "Third app") var third: AppChoice?
    @Parameter(title: "Fourth app") var fourth: AppChoice?
}

struct ChosenProvider<Intent: WidgetConfigurationIntent>: AppIntentTimelineProvider {
    let chosen: (Intent) -> [String]

    func placeholder(in context: Context) -> Entry { Entry(date: .now, data: nil) }
    func snapshot(for intent: Intent, in context: Context) async -> Entry { Entry(date: .now, data: await Store.load(), chosen: chosen(intent)) }
    func timeline(for intent: Intent, in context: Context) async -> Timeline<Entry> {
        Timeline(entries: [await snapshot(for: intent, in: context)], policy: .after(.now.addingTimeInterval(1800)))
    }
}

struct ChosenView: View {
    let entry: Entry
    let count: Int
    @Environment(\.widgetFamily) private var family

    private var apps: [WidgetData.App] {
        let all = entry.data?.apps ?? []
        let chosen = entry.chosen.compactMap { id in all.first { $0.id == id } }
        return Array((chosen.isEmpty ? all : chosen).prefix(count))
    }

    var body: some View {
        Group {
            if apps.isEmpty { Text(entry.data == nil ? "Open XLauncher once" : "No apps installed").font(.subheadline.bold()) }
            else if count == 1, let app = apps.first { single(app).widgetURL(app.link) }
            else if family == .systemMedium {
                LazyVGrid(columns: [GridItem(spacing: 12), GridItem()], alignment: .leading, spacing: 14) {
                    ForEach(apps, id: \.id) { app in Link(destination: app.link) { row(app, lines: 1) } }
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(apps, id: \.id) { app in Link(destination: app.link) { row(app, lines: 3) } }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) { gradient(entry.data) }
    }

    private func single(_ app: WidgetData.App) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Icon(app: app, size: 44)
            Spacer(minLength: 0)
            Text(app.name).font(.headline).lineLimit(1)
            Text(app.news.map { "\($0.title): \($0.text)" } ?? "No news yet").font(.caption).opacity(0.85).lineLimit(2)
        }
    }

    private func row(_ app: WidgetData.App, lines: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(app: app, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.news?.title ?? app.name).font(.subheadline.bold()).lineLimit(1)
                Text(app.news?.text ?? "No news yet").font(.caption).opacity(0.85).lineLimit(lines)
            }
        }
    }
}

@main struct XLauncherWidgets: WidgetBundle {
    var body: some Widget {
        XLauncherWidget()
        AppWidget()
        AppsWidget()
        OpenAppsLiveActivity()
    }
}

struct XLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "XLauncher", provider: Provider()) { WidgetView(entry: $0) }
            .configurationDisplayName("XLauncher")
            .description("Your apps, the time left before renewing, and news from your apps.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct AppWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "XLauncherApp", intent: ChooseApp.self, provider: ChosenProvider { [$0.app?.id].compactMap { $0 } }) {
            ChosenView(entry: $0, count: 1)
        }
        .configurationDisplayName("App")
        .description("One app and its news. Touch and hold the widget, then Edit Widget to choose the app.")
        .supportedFamilies([.systemSmall])
    }
}

struct AppsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "XLauncherApps", intent: ChooseApps.self, provider: ChosenProvider {
            [$0.first, $0.second, $0.third, $0.fourth].compactMap { $0?.id }
        }) { entry in ChosenView(entry: entry, count: 4) }
        .configurationDisplayName("Apps")
        .description("Up to four apps and their news. Touch and hold the widget, then Edit Widget to choose them.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}
