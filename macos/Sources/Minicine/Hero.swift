import SwiftUI

// MARK: - Banner

/// The home banner: a few featured titles that cross-fade every 8 seconds (paused while hovered), each backdrop
/// drifting slowly; it moves at half speed and dims as the page scrolls.
struct HeroView: View {
    let titles: [Title]
    @Binding var index: Int
    let pad: CGFloat
    let height: CGFloat
    /// The page's scroll offset. Read only inside `ScrollLinked`, so scrolling redraws those few layers and never this body.
    let scroll: ScrollOffset
    let away: Bool          // scrolled more than 60% past the banner
    let pageTint: Color
    let paused: Bool
    let play: (Title) -> Void
    let info: (Title) -> Void
    @State private var hovering = false
    // Banner trailer: mounted after the artwork has been shown a while, faded in once it's actually playing.
    @State private var trailerID: String?
    @State private var trailerVisible = false
    @State private var trailerMuted = true
    @State private var appActive = true
    @AppStorage(TrailerSettings.bannerKey) private var bannerTrailers = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.minicineStatic) private var isStatic

    private var title: Title { titles[min(index, titles.count - 1)] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Backdrop: cross-fades between titles, drifts, and lags behind the scroll.
            ZStack {
                Artwork(item: title.item, meta: title.meta, reveal: false)
                    .modifier(KenBurns())
                    .id(title.id)
                    .transition(.opacity)
                if let id = trailerID {
                    TrailerPlayer(videoID: id, muted: trailerMuted, controls: false, cover: true) { state in
                        switch state {
                        case "playing":
                            // A moment for YouTube's own title overlay to clear, then a slow cross-fade in.
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.4))
                                if trailerID == id { withAnimation(.easeInOut(duration: 1.4)) { trailerVisible = true } }
                            }
                        case "ended": endTrailer(advance: true)
                        case let s where s.hasPrefix("error"): endTrailer(advance: false)
                        default: break
                        }
                    }
                    .opacity(trailerVisible ? 1 : 0)
                    .allowsHitTesting(false)
                }
            }
            .frame(height: height).frame(maxWidth: .infinity).clipped()
            .modifier(ScrollLinked(scroll: scroll) { v, y in
                v.offset(y: reduceMotion ? 0 : y * 0.45).overlay(Color.black.opacity(min(0.55, Double(y / height) * 0.8)))
            })

            LinearGradient(stops: [.init(color: pageTint.opacity(0.94), location: 0), .init(color: pageTint.opacity(0.55), location: 0.38),
                                   .init(color: .clear, location: 0.68)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: pageTint, location: 0), .init(color: .clear, location: 0.45)], startPoint: .bottom, endPoint: .top)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 14) {
                    if let logo = title.meta?.logoURL {
                        LogoImage(url: logo).frame(maxWidth: 440, maxHeight: 150, alignment: .bottomLeading)
                            .shadow(color: .black.opacity(0.45), radius: 18)
                    } else {
                        Text(title.displayTitle).font(.system(size: 58, weight: .bold)).tracking(-1).lineLimit(2)
                            .shadow(color: .black.opacity(0.4), radius: 12)
                    }
                    MetaLine(title: title)
                    if let o = title.meta?.overview {
                        Text(o).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
                            .frame(maxWidth: 560, alignment: .leading)
                            .opacity(trailerVisible ? 0 : 1)   // the trailer speaks for itself, like Netflix
                    }
                    HStack(spacing: 10) {
                        Pill(label: title.playLabel, icon: "play.fill", primary: true) { play(title) }
                        Pill(label: "More info", icon: "info.circle") { info(title) }
                    }
                    .padding(.top, 6)
                }
                .id(title.id)
                // The old title leaves quickly; the new one rises in just after, so two logos never overlap.
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: reduceMotion ? 0 : 22))
                        .animation(.spring(response: 0.6 * Motion.slow, dampingFraction: 0.85).delay(0.3 * Motion.slow)),
                    removal: .opacity.animation(.easeIn(duration: 0.18 * Motion.slow))))
                Spacer()
                VStack(alignment: .trailing, spacing: 14) {
                    if trailerVisible {
                        Image(systemName: trailerMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 38, height: 38)
                            .glass(in: Circle())
                            .contentShape(Circle())
                            .modifier(Pressable { trailerMuted.toggle() })
                            .help(trailerMuted ? "Unmute trailer" : "Mute trailer")
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                    if titles.count > 1 { dots }
                }
            }
            .padding(.leading, pad).padding(.trailing, pad)
            .padding(.bottom, 100)
            .modifier(ScrollLinked(scroll: scroll) { v, y in
                v.offset(y: reduceMotion ? 0 : y * 0.18).opacity(1 - min(1, Double(y / (height * 0.7))))
            })
        }
        .frame(height: height)
        .clipped()
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.6), value: trailerVisible)
        // Wait on the artwork, then bring in the trailer (muted), unless something else needs the screen.
        .task(id: "\(title.id)|\(trailerAllowed)") {
            endTrailer(advance: false)
            guard trailerAllowed, let id = title.meta?.trailers?.first else { return }
            try? await Task.sleep(for: .seconds(TrailerSettings.bannerDelay))
            if Task.isCancelled || !trailerAllowed { return }
            trailerMuted = true
            trailerID = id
        }
        .onChange(of: away) { _, away in if away { endTrailer(advance: false) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in appActive = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in appActive = true }
        .task(id: titles.map(\.id) + [paused ? "paused" : "live"]) {   // restarts (a full 8 s) after the details close
            guard titles.count > 1, !isStatic, !paused else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                if Task.isCancelled { return }
                // The banner stays put while a trailer is playing (it moves on when the trailer ends).
                if !hovering && !paused && trailerID == nil { withAnimation(Motion.gentle) { index = (index + 1) % titles.count } }
            }
        }
    }

    private var trailerAllowed: Bool {
        bannerTrailers && !paused && !isStatic && !reduceMotion && appActive && !away
    }

    private func endTrailer(advance: Bool) {
        guard trailerID != nil else { return }
        withAnimation(.easeInOut(duration: 0.8)) { trailerVisible = false }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.85))
            trailerID = nil
            if advance && titles.count > 1 { withAnimation(Motion.gentle) { index = (index + 1) % titles.count } }
        }
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(titles.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? Color.accent : Color.white.opacity(0.35))
                    .frame(width: i == index ? 22 : 7, height: 7)
                    .contentShape(Rectangle().inset(by: -6))
                    .onTapGesture { withAnimation(Motion.gentle) { index = i } }
                    .help(titles[i].displayTitle)
            }
        }
        .animation(Motion.snappy, value: index)
        .padding(.bottom, 12)
    }
}

// MARK: - Row strip

/// A horizontal row: edges fade when there's more to scroll, and chevrons appear on hover.
/// The page's vertical scroll offset, observed only by the layers that move with it (`ScrollLinked`), so a scroll frame
/// doesn't re-evaluate the home screen and every card on it.
@Observable final class ScrollOffset { var y: CGFloat = 0 }

/// Applies a scroll-dependent effect; only this modifier re-renders as the page scrolls. `y` is never negative.
struct ScrollLinked<Out: View>: ViewModifier {
    let scroll: ScrollOffset
    let effect: (AnyView, CGFloat) -> Out
    init(scroll: ScrollOffset, _ effect: @escaping (AnyView, CGFloat) -> Out) { self.scroll = scroll; self.effect = effect }
    func body(content: Content) -> some View { effect(AnyView(content), max(0, scroll.y)) }
}

struct RowStrip<Content: View>: View {
    let height: CGFloat
    let pad: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(edge: .leading)
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0
    @State private var viewport: CGFloat = 1
    @State private var hovering = false
    @Environment(\.minicineStatic) private var isStatic

    var body: some View {
        if isStatic {
            Color.clear.frame(height: height).overlay(alignment: .topLeading) { content().fixedSize() }.clipped()
        } else {
            let fade = 48 / max(1, viewport)
            let canLeft = offset > 4, canRight = offset < maxOffset - 4
            ScrollView(.horizontal) { content() }
                .scrollIndicators(.hidden)
                .scrollPosition($position)
                .onScrollGeometryChange(for: [CGFloat].self) { g in
                    [g.contentOffset.x, max(0, g.contentSize.width - g.containerSize.width), g.containerSize.width]
                } action: { _, v in offset = v[0]; maxOffset = v[1]; viewport = v[2] }
                .mask(LinearGradient(stops: [
                    .init(color: canLeft ? .clear : .black, location: 0), .init(color: .black, location: fade),
                    .init(color: .black, location: 1 - fade), .init(color: canRight ? .clear : .black, location: 1),
                ], startPoint: .leading, endPoint: .trailing))
                .overlay(alignment: .leading) { if hovering && canLeft { chevron("chevron.left") { scroll(-1) } } }
                .overlay(alignment: .trailing) { if hovering && canRight { chevron("chevron.right") { scroll(1) } } }
                .animation(Motion.snappy, value: hovering)
                .onHover { hovering = $0 }
        }
    }

    private func chevron(_ icon: String, action: @escaping () -> Void) -> some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .bold))
            .frame(width: 44, height: 44)
            .glass(in: Circle())
            .contentShape(Circle())
            .modifier(Pressable(action: action))
            .padding(.horizontal, 14)
            .offset(y: -12)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }

    private func scroll(_ dir: CGFloat) {
        withAnimation(Motion.spring) { position.scrollTo(x: min(maxOffset, max(0, offset + dir * (viewport - pad * 2)))) }
    }
}

// MARK: - Toast

/// Bottom notice. With an item it shows the episode's frame, e.g. "Up next".
struct Toast: View {
    let text: String
    var item: Item? = nil
    var body: some View {
        HStack(spacing: 12) {
            if let item {
                Artwork(item: item, preferFrame: true).frame(width: 72, height: 40).clipShape(RoundedRectangle(cornerRadius: 5))
            }
            Text(text).font(.system(size: 14, weight: .medium)).lineLimit(1)
        }
        .padding(.leading, item == nil ? 18 : 8).padding(.trailing, 18).padding(.vertical, item == nil ? 10 : 8)
        .glass(in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
    }
}
