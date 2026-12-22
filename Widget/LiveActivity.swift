import ActivityKit
import SwiftUI
import WidgetKit

/// The open apps in the Dynamic Island and on the Lock Screen. XLauncher starts it; see Sources/OpenAppsActivity.swift.
struct OpenAppsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OpenAppsAttributes.self) { context in
            AppRow(state: context.state)
                .padding()
                .widgetURL(context.state.apps[context.state.current].link)
                .activityBackgroundTint(Badge.color(context.state.theme).mix(with: .black, by: 0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            island(context.state)
        }
    }

    private func currentIcon(_ state: OpenAppsAttributes.ContentState) -> some View {
        let app = state.apps[state.current]
        return Badge(app: app, theme: state.theme, size: 22)
            .accessibilityElement()
            .accessibilityLabel("\(app.name) in XLauncher")
    }

    private func island(_ state: OpenAppsAttributes.ContentState) -> DynamicIsland {
        DynamicIsland {
            DynamicIslandExpandedRegion(.bottom) { AppRow(state: state).padding(.top, 6) } // room for the ring
        } compactLeading: {
            currentIcon(state)
        } compactTrailing: {
            if state.count > 1 { Count(state: state) }
        } minimal: {
            currentIcon(state)
        }
        .widgetURL(state.apps[state.current].link)
    }
}

private struct Count: View {
    let state: OpenAppsAttributes.ContentState

    var body: some View {
        Text("\(state.count)")
            .font(.caption.bold().monospacedDigit())
            .foregroundStyle(Badge.color(state.theme))
            .accessibilityLabel("\(state.count) apps open")
    }
}

/// The app's icon, or its first letter if it has none.
private struct Badge: View {
    let app: OpenAppsAttributes.ContentState.App
    let theme: String
    let size: CGFloat

    static func color(_ theme: String) -> Color {
        let color = ThemeColor(rawValue: theme) ?? .standard
        return Color(red: color.red, green: color.green, blue: color.blue)
    }

    var body: some View {
        Group {
            if let image = app.icon.flatMap(UIImage.init(data:)) {
                Image(uiImage: image).resizable()
            } else {
                Text(app.name.prefix(1).uppercased())
                    .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Self.color(theme))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct AppRow: View {
    let state: OpenAppsAttributes.ContentState

    var body: some View {
        HStack(spacing: 16) {
            ForEach(state.apps, id: \.link) { app in
                Link(destination: app.link) { tile(app) }
            }
            if state.count > state.apps.count {
                Text("+\(state.count - state.apps.count)").font(.headline).opacity(0.7)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
    }

    private func tile(_ app: OpenAppsAttributes.ContentState.App) -> some View {
        VStack(spacing: 4) {
            Badge(app: app, theme: state.theme, size: 40)
                .overlay { if app == state.apps[state.current] { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white, lineWidth: 2).padding(-3) } }
            Text(app.name).font(.caption2).lineLimit(1)
        }
        .frame(maxWidth: 64)
    }
}
