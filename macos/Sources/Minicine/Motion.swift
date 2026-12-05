import AppKit
import CoreImage
import SwiftUI

/// Shared motion: springs everywhere (never linear easing), all of it calmer when Reduce Motion is on.
enum Motion {
    /// MINICINE_SLOWMO=4 slows every animation down (for recording demos).
    static let slow = Double(ProcessInfo.processInfo.environment["MINICINE_SLOWMO"] ?? "") ?? 1
    static let spring = Animation.spring(response: 0.38 * slow, dampingFraction: 0.8)
    static let snappy = Animation.spring(response: 0.26 * slow, dampingFraction: 0.74)
    static let zoom = Animation.spring(response: 0.5 * slow, dampingFraction: 0.86)
    static let gentle = Animation.easeInOut(duration: 0.9 * slow)
    /// The zoom's flight: a smooth, bounce-free curve that ends exactly when it says, so the hand-over is on time.
    static let flight = Animation.smooth(duration: 0.46 * slow, extraBounce: 0)
    static func fade(_ d: Double) -> Animation { .easeOut(duration: d * slow) }

    /// A light tap on Force Touch trackpads.
    static func haptic() { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
}

// MARK: - Glossy tilt

/// Apple TV-style poster: tilts toward the pointer, with a soft highlight that follows it.
struct GlossyTilt: ViewModifier {
    var active: Bool
    var cornerRadius: CGFloat = 8
    @State private var point: CGPoint?        // 0...1 inside the view
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.demoPointer) private var demoPointer

    func body(content: Content) -> some View {
        let p = (active && !reduceMotion) ? (point ?? demoPointer) : nil
        content
            .overlay {
                if let p {
                    RadialGradient(colors: [.white.opacity(0.26), .white.opacity(0.06), .clear],
                                   center: UnitPoint(x: p.x, y: p.y), startRadius: 0, endRadius: max(size.width, size.height) * 0.75)
                        .blendMode(.plusLighter)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .rotation3DEffect(.degrees(p.map { Double($0.y - 0.5) * -7 } ?? 0), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .rotation3DEffect(.degrees(p.map { Double($0.x - 0.5) * 9 } ?? 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let loc) where size.width > 0:
                    withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.8)) {
                        point = CGPoint(x: min(1, max(0, loc.x / size.width)), y: min(1, max(0, loc.y / size.height)))
                    }
                default:
                    withAnimation(Motion.spring) { point = nil }
                }
            }
    }
}

extension EnvironmentValues {
    /// Demo mode: a scripted pointer position for the active card (no real mouse involved).
    @Entry var demoPointer: CGPoint? = nil
}

// MARK: - Loading

/// A moving sheen for images that haven't arrived yet.
struct Shimmer: View {
    @State private var phase: CGFloat = -0.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.minicineStatic) private var isStatic
    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, .white.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: g.size.width * 0.6)
                .offset(x: phase * g.size.width)
        }
        .clipped()
        .onAppear {
            guard !reduceMotion, !isStatic else { return }
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1.2 }
        }
    }
}

/// Images sharpen into place instead of popping in (only the first time each image is shown).
struct Reveal: ViewModifier {
    var key: String? = nil
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.minicineStatic) private var isStatic
    func body(content: Content) -> some View {
        let on = shown || isStatic
        content
            .blur(radius: on || reduceMotion ? 0 : 14)
            .scaleEffect(on || reduceMotion ? 1 : 1.05)
            .opacity(on ? 1 : 0)
            .onAppear {
                if let key, !Shown.first("reveal:" + key) { shown = true; return }
                withAnimation(.easeOut(duration: 0.55)) { shown = true }
            }
    }
}

/// Things that have already animated in this session (so returning to the app or re-laying-out rows never replays it).
@MainActor enum Shown {
    static var keys = Set<String>()
    /// True the first time `key` is seen.
    static func first(_ key: String) -> Bool { keys.insert(key).inserted }
}

/// Cards and rows drift up into place, one after another (once per title per session).
struct StaggerIn: ViewModifier {
    let delay: Double
    var key: String? = nil
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.minicineStatic) private var isStatic
    func body(content: Content) -> some View {
        let on = shown || isStatic
        content
            .opacity(on ? 1 : 0)
            .offset(y: on || reduceMotion ? 0 : 16)
            .onAppear {
                if let key, !Shown.first("stagger:" + key) { shown = true; return }
                withAnimation(Motion.spring.delay(delay)) { shown = true }
            }
    }
}

/// Slow drift on a still backdrop (Ken Burns).
struct KenBurns: ViewModifier {
    @State private var zoomed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.minicineStatic) private var isStatic
    func body(content: Content) -> some View {
        content
            .scaleEffect(zoomed ? 1.07 : 1.0, anchor: UnitPoint(x: 0.6, y: 0.4))
            .onAppear {
                guard !reduceMotion, !isStatic else { return }
                withAnimation(.easeInOut(duration: 22).repeatForever(autoreverses: true)) { zoomed = true }
            }
    }
}

// MARK: - Press feedback

/// Buttons squeeze when pressed and spring back, with a trackpad tap.
struct Pressable: ViewModifier {
    let action: () -> Void
    @State private var taps = 0
    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 1.0, trigger: taps) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    SpringKeyframe(0.9, duration: 0.09, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
                }
            }
            .onTapGesture {
                taps += 1
                Motion.haptic()
                action()
            }
    }
}

/// A gold ring that pulses outwards from a card when it starts playing.
struct PlayPulse: View {
    let trigger: Int
    var cornerRadius: CGFloat = 8
    struct Values { var scale = 1.0; var opacity = 0.0 }
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(Color.accent, lineWidth: 3)
            .keyframeAnimator(initialValue: Values(), trigger: trigger) { view, v in
                view.scaleEffect(v.scale).opacity(v.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) { CubicKeyframe(1.0, duration: 0.01); CubicKeyframe(1.12, duration: 0.6) }
                KeyframeTrack(\.opacity) { LinearKeyframe(0.95, duration: 0.01); LinearKeyframe(0, duration: 0.6) }
            }
            .allowsHitTesting(false)
    }
}

// MARK: - Glass

extension View {
    /// Liquid Glass on macOS 26+, frosted material before that (a flat fill when rendering offscreen).
    func glass<S: Shape>(in shape: S, tint: Color? = nil) -> some View { modifier(GlassSurface(shape: shape, tint: tint)) }
}

struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    @Environment(\.minicineStatic) private var isStatic
    func body(content: Content) -> some View {
        if isStatic {
            content.background(Color(white: 0.14).opacity(0.92), in: shape)
        } else if #available(macOS 26.0, *) {
            content.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

// MARK: - Colour from artwork

enum Ambient {
    static let context = CIContext(options: [.workingColorSpace: NSNull()])

    /// The artwork's average colour, pushed a little more saturated and kept in a usable brightness range.
    static func color(of image: NSImage) -> Color? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ci = CIImage(cgImage: cg)
        guard let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)]),
              let out = f.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let ns = NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: min(0.85, s * 1.5 + 0.08), brightness: min(0.75, max(0.38, b * 1.5)))
    }
}

/// Positions of things the zoom transition flies between. A reference type, so writing to it never re-renders.
final class FrameStore {
    var cards: [Cell: CGRect] = [:]
    var detailHero: CGRect?
}

/// The zoom transition's flying artwork. It's always drawn at one fixed size and only *scaled and moved*,
/// so the picture keeps its crop all the way (cards and the detail banner are both 16:9).
struct Flight: Equatable {
    var title: Title
    var size: CGSize          // drawn size, before scaling
    var scale: CGFloat = 1
    var center: CGPoint
    var topRadius: CGFloat    // in drawn (unscaled) points
    var bottomRadius: CGFloat
    var launched = false
    /// 0 = looks like the card (its bottom shading), 1 = looks like the detail banner (its gradients).
    var shade: Double = 0
    var opacity: Double = 1

    /// Sitting exactly on a card.
    static func onCard(_ t: Title, _ card: CGRect) -> Flight {
        Flight(title: t, size: card.size, center: CGPoint(x: card.midX, y: card.midY), topRadius: 8, bottomRadius: 8)
    }
    /// Drawn at banner size but scaled down onto a card (looks identical to `onCard`).
    static func shrunk(_ t: Title, banner: CGRect, card: CGRect) -> Flight {
        let s = card.width / max(1, banner.width)
        return Flight(title: t, size: banner.size, scale: s, center: CGPoint(x: card.midX, y: card.midY),
                      topRadius: 8 / s, bottomRadius: 8 / s, launched: true, shade: 0)
    }
    /// Exactly over the detail panel's banner (rounded top like the panel, square bottom).
    static func onBanner(_ t: Title, _ banner: CGRect) -> Flight {
        Flight(title: t, size: banner.size, center: CGPoint(x: banner.midX, y: banner.midY), topRadius: 16, bottomRadius: 0, launched: true, shade: 1)
    }

    static func == (a: Flight, b: Flight) -> Bool {
        a.title.id == b.title.id && a.size == b.size && a.scale == b.scale && a.center == b.center
            && a.topRadius == b.topRadius && a.bottomRadius == b.bottomRadius && a.launched == b.launched
            && a.shade == b.shade && a.opacity == b.opacity
    }
}

extension View {
    func withoutAnimation(_ change: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, change)
    }
}
