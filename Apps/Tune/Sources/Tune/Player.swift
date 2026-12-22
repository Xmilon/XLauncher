import AVFoundation
import MediaPlayer
import UIKit
import os

struct Track {
    let title: String
    let artist: String
    let url: URL
    let color: UIColor
}

/// Plays a playlist like music apps do: AVPlayer, a .playback audio session, Lock Screen info and controls.
@MainActor @Observable final class Player {
    let tracks: [Track]
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    var track: Track { tracks[index] }
    private let player = AVPlayer()
    private var status: NSKeyValueObservation?
    private var ticks = 0
    private let log = Logger(subsystem: "com.xmilon.tune", category: "play")

    init() {
        let archive = "https://archive.org/download/"
        tracks = [
            Track(title: "Waltz in A minor", artist: "Frédéric Chopin", url: URL(string: archive + "parso-08e57b88c8badbff300ef033655023e035bbfe2a/000_Waltz_no_19_-_op_posth_A_minor.mp3")!, color: .systemPink),
            Track(title: "Grande Valse Brillante", artist: "Frédéric Chopin", url: URL(string: archive + "parso-1156004eeb5fe19016e5be19e02efbfd0d26d675/000_Grande_Valse_Brilliante_Op_18_in_E_Flat_Major.mp3")!, color: .systemIndigo),
            Track(title: "Nocturne in G major", artist: "Frédéric Chopin", url: URL(string: archive + "parso-1c53a71e4ef6f47591ab605d801bc3780b27824a/000_Chopin_Nocturne_Op_37_no_2_in_G_major_Olga_Gurevich.mp3")!, color: .systemTeal),
            Track(title: "Offline tune", artist: "Tune", url: Player.offlineTune(), color: .systemOrange),
        ]
        load()
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(1) }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            let resume = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            MainActor.assumeIsolated {
                if began { self?.pause() } else if resume { self?.play() }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            // Headphones unplugged: stop instead of playing out loud.
            guard note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player, MPRemoteCommandEvent) -> Void) {
            command.addTarget { [weak self] event in
                MainActor.assumeIsolated { if let self { action(self, event) } }
                return .success
            }
        }
        on(commands.playCommand) { player, _ in player.play() }
        on(commands.pauseCommand) { player, _ in player.pause() }
        on(commands.togglePlayPauseCommand) { player, _ in player.isPlaying ? player.pause() : player.play() }
        on(commands.nextTrackCommand) { player, _ in player.skip(1) }
        on(commands.previousTrackCommand) { player, _ in player.back() }
        on(commands.changePlaybackPositionCommand) { player, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { player.seek(to: event.positionTime) }
        }
    }

    func play() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        player.play()
        isPlaying = true
        changed()
    }

    func pause() {
        player.pause()
        isPlaying = false
        changed()
    }

    func skip(_ by: Int) {
        index = (index + by + tracks.count) % tracks.count
        load()
        if isPlaying { player.play() }
    }

    /// Like music apps: back to the start first, the track before only near the start.
    func back() {
        elapsed > 3 ? seek(to: 0) : skip(-1)
    }

    func seek(to seconds: Double) {
        elapsed = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        changed()
    }

    private func load() {
        let item = AVPlayerItem(url: track.url)
        elapsed = 0
        duration = 0
        // A track that cannot load (no internet) is skipped; the last one is on the phone.
        status = Player.onFailure(of: item) { [weak self] in
            Task { @MainActor in self?.log.error("TUNE could not load a track"); self?.skip(1) }
        }
        player.replaceCurrentItem(with: item)
        changed()
    }

    private func tick(_ seconds: Double) {
        elapsed = seconds
        if let length = player.currentItem?.duration.seconds, length.isFinite, length != duration {
            duration = length
            changed()
        }
        ticks += 1
        // Shows in the device log whether this process still runs and plays, for testing background audio.
        if ticks % 5 == 0 { log.log("TUNE playing \(self.player.rate > 0) track \(self.index) at \(Int(seconds))") }
    }

    private func changed() {
        let image = Player.artwork(track.color)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyArtwork: Player.artwork(of: image),
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
    }

    // Not on the main actor: iOS calls these from its own queues, and Swift stops the app if a main-actor closure runs there.
    nonisolated private static func artwork(of image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    nonisolated private static func onFailure(of item: AVPlayerItem, _ failed: @escaping @Sendable () -> Void) -> NSKeyValueObservation {
        item.observe(\.status) { item, _ in if item.status == .failed { failed() } }
    }

    static func artwork(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
            let note = UIImage(systemName: "music.note", withConfiguration: UIImage.SymbolConfiguration(pointSize: 260))!.withTintColor(.white)
            note.draw(at: CGPoint(x: 300 - note.size.width / 2, y: 300 - note.size.height / 2))
        }
    }

    /// Four notes as a WAV file, written once, for playing without internet.
    private static func offlineTune() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("offline.wav")
        let rate = 22050
        var samples: [Int16] = []
        for _ in 0..<4 {
            for frequency in [440.0, 554.37, 659.25, 554.37] {
                for i in 0..<rate * 2 / 5 {
                    let t = Double(i) / Double(rate)
                    let fade = min(1, t * 50, (0.4 - t) * 20) // no clicks between notes
                    samples.append(Int16(sin(2 * .pi * frequency * t) * fade * 8000))
                }
            }
        }
        var data = Data()
        func add(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        add("RIFF"); add(UInt32(36 + samples.count * 2)); add("WAVE")
        add("fmt "); add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        add("data"); add(UInt32(samples.count * 2))
        samples.forEach { add($0) }
        try? data.write(to: url)
        return url
    }
}
