import AppIntents
import SwiftUI

/// iOS lets only the Shortcuts app add icons without a web page behind them. XLauncher's apps are listed there ready-made (HomeIcons).
struct HomeScreenView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Tap the button below. Shortcuts opens with your apps.", systemImage: "1.circle.fill")
                    Label("Touch and hold an app, then tap Add to Home Screen.", systemImage: "2.circle.fill")
                    Label("Tap the check mark. Name and icon are already set.", systemImage: "3.circle.fill")
                    ShortcutsLink().frame(maxWidth: .infinity).padding(.vertical, 8)
                    Text("With iOS cards, an icon opens the app's own card. Otherwise it opens XLauncher with the app inside.\n\nOlder icons that open an empty page first come from the XLauncher icons profile. Remove them in the Settings app: General > VPN & Device Management.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .card()
                .padding()
            }
            .background(Backdrop())
            .navigationTitle("Home Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
    }
}
