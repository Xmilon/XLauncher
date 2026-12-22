import GloomCore
import SwiftUI

@main struct GloomApp: App {
    var body: some Scene {
        WindowGroup { GloomView().statusBarHidden().persistentSystemOverlays(.hidden) }
    }
}

@MainActor @Observable final class Game {
    private(set) var image: CGImage?
    private(set) var status = GloomStatus()
    private(set) var milliseconds = 0.0
    let problem: String?
    @ObservationIgnored var stick = CGSize.zero
    @ObservationIgnored var look: CGFloat = 0
    @ObservationIgnored var firing = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last = 0.0

    init() {
        problem = gloom_start().map { String(cString: $0) }
        gloom_reset()
        guard problem == nil else { return }
        link = CADisplayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    func restart() { gloom_reset() }

    @objc private func step(_ link: CADisplayLink) {
        let seconds = last == 0 ? 0 : link.timestamp - last
        last = link.timestamp
        let input = GloomInput(forward: Float(-stick.height), strafe: Float(stick.width), turn: seconds > 0 ? Float(look * 0.006 / seconds) : 0, fire: firing)
        look = 0
        let size = Int(GLOOM_WIDTH * GLOOM_HEIGHT) * 4
        var pixels = Data(count: size)
        let start = CACurrentMediaTime()
        pixels.withUnsafeMutableBytes { gloom_frame(input, Float(seconds), $0.bindMemory(to: UInt32.self).baseAddress) }
        milliseconds = milliseconds * 0.95 + (CACurrentMediaTime() - start) * 1000 * 0.05
        image = CGDataProvider(data: pixels as CFData).flatMap {
            CGImage(width: Int(GLOOM_WIDTH), height: Int(GLOOM_HEIGHT), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(GLOOM_WIDTH) * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        status = gloom_status()
    }
}

struct GloomView: View {
    @State private var game = Game()
    @State private var thumb = CGSize.zero
    @State private var lastLook: CGFloat?

    var body: some View {
        ZStack {
            Color.black
            if let problem = game.problem {
                ContentUnavailableView("Gloom needs JIT", systemImage: "bolt.slash.fill", description: Text(problem)).foregroundStyle(.white)
            } else {
                if let image = game.image { Image(decorative: image, scale: 1).resizable().interpolation(.none).aspectRatio(contentMode: .fill) }
                controls
                VStack { hud; Spacer() }.padding(.horizontal, 60).padding(.top, 14)
                if game.status.dead || game.status.won { ending }
            }
        }
        .ignoresSafeArea()
    }

    private var hud: some View {
        HStack(spacing: 22) {
            Label("\(game.status.health)", systemImage: "heart.fill").foregroundStyle(.red)
            Label("\(game.status.ammo)", systemImage: "bolt.horizontal.fill").foregroundStyle(.yellow)
            Label("\(game.status.kills)/\(game.status.enemies)", systemImage: "flame.fill").foregroundStyle(.orange)
            Spacer()
            Text("JIT  \(game.milliseconds, specifier: "%.1f") ms").foregroundStyle(.green)
        }
        .font(.system(.headline, design: .monospaced)).shadow(color: .black, radius: 2)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Color.clear.contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let length = max(1, hypot(drag.translation.width, drag.translation.height) / 50)
                thumb = CGSize(width: drag.translation.width / length, height: drag.translation.height / length)
                game.stick = CGSize(width: thumb.width / 50, height: thumb.height / 50)
            }.onEnded { _ in thumb = .zero; game.stick = .zero })
            .overlay(alignment: .bottomLeading) {
                Circle().fill(.white.opacity(0.12)).frame(width: 120)
                    .overlay { Circle().fill(.white.opacity(0.35)).frame(width: 50).offset(thumb) }
                    .padding(.leading, 70).padding(.bottom, 34).allowsHitTesting(false)
            }
            Color.clear.contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                game.look += drag.location.x - (lastLook ?? drag.location.x)
                lastLook = drag.location.x
            }.onEnded { _ in lastLook = nil })
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "scope").font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 92, height: 92).background(.red.opacity(0.45), in: .circle).contentShape(.circle)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in game.firing = true }.onEnded { _ in game.firing = false })
                    .accessibilityLabel("Fire").accessibilityAddTraits(.isButton)
                    .padding(.trailing, 70).padding(.bottom, 40)
            }
        }
    }

    private var ending: some View {
        VStack(spacing: 16) {
            Text(game.status.won ? "You cleared the level" : "You died").font(.largeTitle.bold())
            Button("Play again") { game.restart() }.buttonStyle(.glassProminent).tint(.red)
        }
        .foregroundStyle(.white).padding(34).background(.black.opacity(0.7), in: .rect(cornerRadius: 28))
    }
}
