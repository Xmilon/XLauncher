import ActivityKit
import AVFAudio
import UIKit

/// Keeps a Live Activity in step with the switcher's open apps. iOS shows it in the Dynamic Island
/// and on the Lock Screen, but never while XLauncher itself is on screen.
@MainActor enum OpenAppsActivity {
    /// App folder names, the current one's index and the theme.
    private static var shown: [String]?
    /// Changes run one after another, so an update never overtakes the request that starts the activity.
    private static var work: Task<Void, Never>?

    static func show(_ apps: [IPAApp], current: Int) {
        guard !apps.isEmpty else { return end() }
        let theme = UserDefaults.standard.string(forKey: "theme") ?? ThemeColor.standard.rawValue
        let key = apps.map(\.id) + ["\(current)", theme]
        guard key != shown else { return }
        shown = key
        var some = Array(apps.prefix(4))
        if current >= some.count { some[some.count - 1] = apps[current] }
        let state = OpenAppsAttributes.ContentState(
            // iOS allows 4 KB in all. The current app's icon is the one in the Dynamic Island, so it gets the most.
            apps: some.enumerated().map { index, app in
                let limit = some.count == 1 ? 2200 : index == min(current, some.count - 1) ? 1100 : 1100 / (some.count - 1)
                return .init(name: String(app.name.prefix(30)), link: AppLink.url(opening: app.id), icon: icon(of: app, limit: limit))
            },
            count: apps.count, current: min(current, some.count - 1), theme: theme)
        then {
            // Lowest relevance: Spotify, VPNs and other apps' activities keep the island; ours takes what is left.
            let content = ActivityContent(state: state, staleDate: nil, relevanceScore: 0)
            if let activity = Activity<OpenAppsAttributes>.activities.first(where: { $0.activityState == .active }) {
                await activity.update(content)
            } else if ActivityAuthorizationInfo().areActivitiesEnabled {
                // iOS refuses this in the background; then the next change tries again.
                do { _ = try Activity.request(attributes: OpenAppsAttributes(), content: content) } catch { await MainActor.run { shown = nil } }
            }
        }
    }

    /// When XLauncher goes to the background. If something plays already, iOS's own player, with the cover and
    /// controls, gets the island. Otherwise ours stays only for an app that goes on working: such an app, like Void
    /// during a command, starts to play silence as it leaves the screen, and iOS freezes all others.
    /// Ours comes back with XLauncher.
    static func leftScreen() {
        guard shown != nil else { return }
        let task = UIApplication.shared.beginBackgroundTask()
        let music = AVAudioSession.sharedInstance().isOtherAudioPlaying
        Task {
            if !music { try? await Task.sleep(for: .seconds(1.5)) }
            // Back in front meanwhile: nothing to hide.
            if UIApplication.shared.applicationState == .background, music || !AVAudioSession.sharedInstance().isOtherAudioPlaying { end() }
            await work?.value
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// The sharpest small picture that fits in so many bytes.
    private static func icon(of app: IPAApp, limit: Int) -> Data? {
        guard let image = app.icon.flatMap({ UIImage(contentsOfFile: $0.path) }) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        for (side, quality) in [(80, 0.8), (66, 0.7), (66, 0.5), (54, 0.5), (44, 0.4), (36, 0.3)] {
            let area = CGRect(x: 0, y: 0, width: side, height: side)
            let data = UIGraphicsImageRenderer(bounds: area, format: format).jpegData(withCompressionQuality: quality) { _ in image.draw(in: area) }
            if data.count <= limit { return data }
        }
        return nil
    }

    static func end() {
        guard shown != nil || !Activity<OpenAppsAttributes>.activities.isEmpty else { return }
        shown = nil
        then { await endAll() }
    }

    /// Once per start: ends one left over from when iOS stopped XLauncher, and ends this one when XLauncher quits.
    static func start() {
        end()
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            // iOS stops the process right after this returns, so wait here, a second at most.
            let done = DispatchSemaphore(value: 0)
            Task.detached { await endAll(); done.signal() }
            _ = done.wait(timeout: .now() + 1)
        }
    }

    private nonisolated static func endAll() async {
        for activity in Activity<OpenAppsAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private static func then(_ change: @escaping @Sendable () async -> Void) {
        let previous = work
        work = Task { await previous?.value; await change() }
    }
}
