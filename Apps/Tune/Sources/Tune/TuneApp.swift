import SwiftUI

@main struct TuneApp: App {
    @State private var player = Player()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 20) {
                Image(uiImage: Player.artwork(player.track.color))
                    .resizable()
                    .frame(width: 260, height: 260)
                    .clipShape(.rect(cornerRadius: 24))
                VStack {
                    Text(player.track.title).font(.title2.bold())
                    Text(player.track.artist).foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { player.elapsed }, set: { player.seek(to: $0) }), in: 0...max(player.duration, 1))
                    .accessibilityLabel("Position")
                HStack(spacing: 40) {
                    Button("Previous", systemImage: "backward.fill") { player.back() }
                    Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                        player.isPlaying ? player.pause() : player.play()
                    }
                    .font(.largeTitle)
                    Button("Next", systemImage: "forward.fill") { player.skip(1) }
                }
                .labelStyle(.iconOnly)
                .font(.title)
            }
            .padding(32)
            .tint(.pink)
        }
    }
}
