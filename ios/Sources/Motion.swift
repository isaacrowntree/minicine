import ImageIO
import MediaPlayer
import SwiftUI

// The phone's share of Minicine's motion: things arrive once (never replayed when you come back), respond to a press,
// and take their colour from the artwork, as on the Mac.

/// What has already animated in this session.
@MainActor enum Shown { static var ids = Set<String>() }

/// Fades and rises into place the first time it appears; later appearances are instant.
struct Reveal: ViewModifier {
    let id: String
    let index: Int
    @State private var on: Bool
    init(id: String, index: Int) {
        self.id = id; self.index = index
        _on = State(initialValue: Shown.ids.contains(id) || UIAccessibility.isReduceMotionEnabled)
    }
    func body(content: Content) -> some View {
        content.opacity(on ? 1 : 0).offset(y: on ? 0 : 18)
            .onAppear {
                guard !on else { return }
                Shown.ids.insert(id)
                withAnimation(.spring(duration: 0.6, bounce: 0.12).delay(min(Double(index) * 0.06, 0.42))) { on = true }
            }
    }
}

extension View {
    func reveal(_ id: String, _ index: Int = 0) -> some View { modifier(Reveal(id: id, index: index)) }
    func shimmer() -> some View { modifier(Shimmer()) }
}

/// A card or button that gives a little under the finger.
struct PressStyle: ButtonStyle {
    var scale = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.spring(duration: 0.28, bounce: 0.3), value: configuration.isPressed)
    }
}

/// The moving highlight on placeholders while the library is first read.
struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { g in
                LinearGradient(colors: [.clear, .white.opacity(0.09), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.7).offset(x: phase * g.size.width * 1.3)
            }
            .mask(content)
            .allowsHitTesting(false)
        }
        .onAppear { withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) { phase = 1 } }
    }
}

enum Haptic {
    @MainActor static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    @MainActor static func play() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}

/// The colour a title's artwork gives off: its page and the banner are tinted with it.
@MainActor @Observable
final class Ambient {
    static let shared = Ambient()
    private(set) var colors: [String: Color] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    func color(_ url: URL?) -> Color? { url.flatMap { colors[$0.path] } }

    func load(_ url: URL?) async {
        guard let url, !asked.contains(url.path) else { return }
        asked.insert(url.path)
        if let c = await Task.detached(priority: .utility, operation: { Ambient.average(url) }).value {
            withAnimation(.easeInOut(duration: 0.6)) { colors[url.path] = c }
        }
    }

    nonisolated private static func average(_ url: URL) -> Color? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 48] as CFDictionary),
              let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let data = ctx.data else { return nil }
        let p = data.bindMemory(to: UInt8.self, capacity: 256)
        var r = 0.0, g = 0.0, b = 0.0
        for i in 0..<64 { r += Double(p[i * 4]); g += Double(p[i * 4 + 1]); b += Double(p[i * 4 + 2]) }
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        UIColor(red: r / 64 / 255, green: g / 64 / 255, blue: b / 64 / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        // Deep and a little richer than the plain average, so text stays readable on it.
        return Color(hue: h, saturation: min(0.75, s * 1.35), brightness: min(max(v, 0.22), 0.42))
    }
}

/// Lock screen, Control Centre and headphone buttons (AirPods play / pause, skip).
@MainActor enum NowPlaying {
    private static var wired = false

    static func wire(_ p: PlayerModel) {
        guard !wired else { return }
        wired = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak p] _ in if p?.paused == true { p?.togglePause() }; return .success }
        c.pauseCommand.addTarget { [weak p] _ in if p?.paused == false { p?.togglePause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak p] _ in p?.togglePause(); return .success }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.addTarget { [weak p] _ in p?.seek(by: 10); return .success }
        c.skipBackwardCommand.addTarget { [weak p] _ in p?.seek(by: -10); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak p] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { p?.seek(to: e.positionTime) }
            return .success
        }
    }

    static func update(_ p: PlayerModel, title: String, art: UIImage?) {
        guard let item = p.item else { clear(); return }
        var info: [String: Any] = [MPMediaItemPropertyTitle: item.kind == .episode ? "\(title) \(item.epLabel)" : title,
                                   MPMediaItemPropertyPlaybackDuration: p.duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: p.position,
                                   MPNowPlayingInfoPropertyPlaybackRate: p.paused ? 0.0 : 1.0]
        if let art { info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: art.size) { _ in art } }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    static func clear() { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
}

// MARK: - Glass

extension View {
    /// Floating controls: Liquid Glass where the system has it (iOS 26), the blurred material before that.
    @ViewBuilder func glass(in shape: some Shape) -> some View {
        if #available(iOS 26.0, *) { glassEffect(.regular, in: shape) } else { background(.ultraThinMaterial, in: shape) }
    }

    /// A card in a shelf eases in from the edge of the row as it scrolls into view (the system's scroll transition).
    func shelfEdge() -> some View {
        scrollTransition(.interactive, axis: .horizontal) { c, phase in
            c.opacity(phase.isIdentity ? 1 : 0.55).scaleEffect(phase.isIdentity ? 1 : 0.93)
        }
    }
}
