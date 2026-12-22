import SwiftUI

/// Everything about Home Screen icons in one place: what will be there, one button, and the two taps iOS keeps for itself.
struct HomeScreenView: View {
    let launcher: Launcher
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 14) {
                        Text("Tap an app to add or remove its icon.").font(.footnote).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 70))], spacing: 18) {
                            ForEach(launcher.apps) { app in
                                Button { launcher.toggleIcon(app) } label: {
                                    VStack(spacing: 6) {
                                        AppIcon(app: app, size: 60)
                                            .opacity(launcher.isIconChosen(app) ? 1 : 0.3)
                                            .overlay(alignment: .topTrailing) {
                                                Image(systemName: launcher.isIconChosen(app) ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(launcher.isIconChosen(app) ? Color.green : Color.secondary)
                                                    .background(.background, in: .circle)
                                            }
                                        Text(app.name).font(.caption2).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(launcher.isIconChosen(app) ? .isSelected : [])
                            }
                        }
                    }
                    .card()
                    if launcher.iconsWait {
                        VStack(alignment: .leading, spacing: 10) {
                            if launcher.preparesIcons {
                                Text("XLauncher taps through Settings for you. Just enter your passcode when iOS asks.")
                            } else {
                                Label("Tap Profile Downloaded at the top of Settings", systemImage: "1.circle.fill")
                                Label("Tap Install and enter your passcode", systemImage: "2.circle.fill")
                            }
                            Text("The new icons replace the old set.").font(.footnote).foregroundStyle(.secondary)
                        }
                        .card()
                    }
                }
                .padding()
            }
            .background(Backdrop())
            .safeAreaInset(edge: .bottom) {
                Button {
                    if launcher.iconsWait { launcher.openProfileSettings() } else { Task { await launcher.updateHomeScreen() } }
                } label: {
                    Group { if launcher.preparesIcons { ProgressView() } else { Text(launcher.iconsWait ? "Open Settings" : "Add to Home Screen").font(.headline) } }
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.glassProminent)
                .disabled(launcher.preparesIcons || launcher.chosenIconApps().isEmpty)
                .padding()
            }
            .navigationTitle("Home Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .sheet(item: Bindable(launcher).iconProfile, onDismiss: launcher.iconProfileClosed) { SafariView(url: $0.url) }
    }
}
