import SwiftUI

/// Full-screen playback with touch controls. Tap to show or hide them, double-tap a side to skip, drag sideways to
/// move through the video.
struct PlayerScreen: View {
    @Environment(Library.self) private var lib
    @State private var controls = true
    @State private var scrub: Double?
    @State private var hide: Task<Void, Never>?
    @State private var skipped: (forward: Bool, n: Int)?
    @State private var skipCount = 0
    @State private var dragFrom: Double?
    private var p: PlayerModel { lib.player }

    private var show: Title? { p.item.flatMap { i in lib.titles.first { $0.type == .show ? $0.episodes.contains { $0.id == i.id } : $0.item.id == i.id } } }

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black.ignoresSafeArea()
                if let core = p.core { MPVSurface(core: core).ignoresSafeArea() }
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { skip(false) }.onTapGesture { toggle() }
                    Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { skip(true) }.onTapGesture { toggle() }
                }
                .ignoresSafeArea()
                .gesture(DragGesture(minimumDistance: 24).onChanged { d in
                    // A drag across the whole screen moves 90 seconds: fine enough to find a line, quick enough to skip an intro.
                    guard abs(d.translation.width) > abs(d.translation.height) || dragFrom != nil else { return }
                    if dragFrom == nil { dragFrom = p.position }
                    scrub = min(max(0, (dragFrom ?? 0) + d.translation.width / g.size.width * 90), p.duration)
                }.onEnded { _ in
                    if dragFrom != nil, let s = scrub { p.seek(to: s) }
                    dragFrom = nil; scrub = nil
                })
                if let s = skipped { skipBubble(s.forward).id(s.n).frame(maxWidth: .infinity, alignment: s.forward ? .trailing : .leading).padding(.horizontal, 70).allowsHitTesting(false) }
                if p.loading && !p.failed { ProgressView().controlSize(.large).tint(.white) }
                if p.failed {
                    VStack(spacing: 12) {
                        Text("This video couldn’t be played.").font(.headline)
                        Button("Close") { p.close(saving: false) }.buttonStyle(.bordered)
                    }
                }
                if let from = dragFrom, let s = scrub {
                    VStack(spacing: 4) {
                        Text(clock(s)).font(.system(size: 34, weight: .semibold).monospacedDigit())
                        Text((s >= from ? "+" : "−") + clock(abs(s - from))).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 22).padding(.vertical, 12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).allowsHitTesting(false)
                }
                if controls && !p.failed && dragFrom == nil { overlay.transition(.opacity) }
                if let next = p.upNext, !controls { upNext(next).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
        }
        .foregroundStyle(.white)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .animation(.easeInOut(duration: 0.22), value: controls)
        .animation(.spring(duration: 0.4), value: p.upNext?.id)
        .onAppear { wake(); NowPlaying.wire(p); nowPlaying() }
        .onDisappear { NowPlaying.clear() }
        .onChange(of: p.paused) { _, _ in wake(); nowPlaying() }
        .onChange(of: p.item?.id) { _, _ in nowPlaying() }
        .onChange(of: p.loading) { _, _ in nowPlaying() }
    }

    private func nowPlaying() {
        guard let item = p.item else { return }
        let art = lib.wideArt(item, show?.meta).flatMap { ImageStore.shared.images[$0.path] }
        NowPlaying.update(p, title: show?.displayTitle ?? item.title, art: art)
    }

    private func toggle() { controls.toggle(); if controls { wake() } }

    private func skip(_ forward: Bool) {
        Haptic.tap()
        p.seek(by: forward ? 10 : -10)
        skipCount += 1
        let n = skipCount
        withAnimation(.spring(duration: 0.25)) { skipped = (forward, n) }
        Task { try? await Task.sleep(for: .seconds(0.6)); if skipCount == n { withAnimation(.easeOut(duration: 0.25)) { skipped = nil } } }
        if controls { wake() }
    }

    private func skipBubble(_ forward: Bool) -> some View {
        Image(systemName: forward ? "goforward.10" : "gobackward.10").font(.system(size: 34, weight: .medium))
            .padding(18).background(.ultraThinMaterial, in: Circle()).transition(.scale(scale: 0.7).combined(with: .opacity))
    }

    /// Shows the controls, then hides them after a few seconds of playing.
    private func wake() {
        controls = true
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled && !p.paused && scrub == nil { controls = false }
        }
    }

    private var overlay: some View {
        let item = p.item
        return ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
            VStack {
                HStack(spacing: 12) {
                    Button { p.close() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle()) }
                        .accessibilityLabel("Close")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(show?.displayTitle ?? item?.title ?? "").font(.headline).lineLimit(1)
                        if let item, item.kind == .episode {
                            Text([item.epLabel, show?.meta?.episode(item.season, item.episode)?.name.orNil].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                    }
                    Spacer()
                    if let item {
                        let r = lib.trackChoice(item).resolved(for: item)
                        if item.audioTracks.count > 1 {
                            trackMenu(item, audio: true, current: p.aid, icon: "speaker.wave.2.fill") { t in p.choose(audio: t, sub: item.subTracks.first { $0.n == p.sid }, subOff: p.sid == nil); wake() }
                        }
                        if !item.subTracks.isEmpty {
                            trackMenu(item, audio: false, current: p.sid, icon: "captions.bubble.fill") { t in p.choose(audio: item.audioTracks.first { $0.n == p.aid } ?? r.audio, sub: t, subOff: t == nil); wake() }
                        }
                    }
                }
                Spacer()
                HStack(spacing: 44) {
                    Button { skip(false) } label: { Image(systemName: "gobackward.10").font(.system(size: 30)).frame(width: 60, height: 60) }.accessibilityLabel("Back 10 seconds")
                    Button { Haptic.tap(); p.togglePause() } label: {
                        Image(systemName: p.paused ? "play.fill" : "pause.fill").font(.system(size: 40)).contentTransition(.symbolEffect(.replace))
                            .frame(width: 84, height: 84).background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel(p.paused ? "Play" : "Pause")
                    Button { skip(true) } label: { Image(systemName: "goforward.10").font(.system(size: 30)).frame(width: 60, height: 60) }.accessibilityLabel("Forward 10 seconds")
                }
                .buttonStyle(PressStyle(scale: 0.9))
                Spacer()
                HStack(spacing: 12) {
                    Text(clock(scrub ?? p.position)).font(.caption.monospacedDigit())
                    Scrubber(position: p.position, duration: p.duration, scrub: $scrub, commit: { p.seek(to: $0) }, touched: wake)
                    Text("-" + clock(max(0, p.duration - (scrub ?? p.position)))).font(.caption.monospacedDigit())
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
    }

    /// In the last seconds of an episode: the next one, ready to start.
    private func upNext(_ next: Item) -> some View {
        let m = show?.meta
        return Button { Haptic.play(); lib.play(next) } label: {
            HStack(spacing: 12) {
                FileImage(url: lib.episodeArt(next, m), maxPixel: 400).frame(width: 112, height: 63).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay { Image(systemName: "play.fill").font(.callout).padding(9).background(.black.opacity(0.5), in: Circle()) }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Next episode in \(max(0, Int((p.duration - p.position).rounded())))").font(.caption).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
                    Text(m?.episode(next.season, next.episode)?.name.orNil ?? next.epLabel).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(next.epLabel).font(.caption2).foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: 190, alignment: .leading)
            }
            .padding(8).padding(.trailing, 8).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(24)
    }

    private func trackMenu(_ item: Item, audio: Bool, current: Int?, icon: String, pick: @escaping (Track?) -> Void) -> some View {
        Menu {
            if !audio { Button { pick(nil) } label: { if current == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") } } }
            ForEach(audio ? item.audioTracks : item.subTracks) { t in
                Button { pick(t) } label: { if t.n == current { Label(t.label, systemImage: "checkmark") } else { Text(t.label) } }
            }
        } label: { Image(systemName: icon).font(.body).frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle()) }
            .accessibilityLabel(audio ? "Audio" : "Subtitles")
    }

    private func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// The timeline: a thin line that thickens under the finger.
struct Scrubber: View {
    let position: Double
    let duration: Double
    @Binding var scrub: Double?
    let commit: (Double) -> Void
    let touched: () -> Void
    @State private var held = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, v = duration > 0 ? min(1, max(0, (scrub ?? position) / duration)) : 0
            let h: CGFloat = held ? 8 : 4, knob: CGFloat = held ? 20 : 12
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28)).frame(height: h)
                Capsule().fill(Color.accent).frame(width: max(h, w * v), height: h)
                Circle().fill(.white).frame(width: knob, height: knob).shadow(color: .black.opacity(0.4), radius: 3).offset(x: w * v - knob / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                if !held { held = true; Haptic.tap() }
                scrub = min(1, max(0, d.location.x / w)) * duration
                touched()
            }.onEnded { _ in
                if let s = scrub { commit(s) }
                scrub = nil; held = false
                touched()
            })
            .animation(.spring(duration: 0.25), value: held)
        }
        .frame(height: 34)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(position)) of \(Int(duration)) seconds")
        .accessibilityAdjustableAction { d in commit(position + (d == .increment ? 10 : -10)) }
    }
}
