import SwiftUI

func clock(_ t: Double) -> String {
    let s = Int(max(0, t)), h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

struct WatchedTick: View {
    var size: CGFloat = 20
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: size))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.black, Color.accent)
            .shadow(color: .black.opacity(0.5), radius: 3)
            .help("Watched")
    }
}

/// Right-click menu for a title (also the "…" menu on the detail screen).
struct TitleMenu: View {
    let title: Title
    let info: (() -> Void)?
    let trash: () -> Void
    @Environment(Library.self) private var lib

    var body: some View {
        Button(title.playLabel) { lib.play(title.item) }
        if title.item.inProgress { Button("Play from the Start") { lib.play(title.item, fromStart: true) } }
        if let info { Button("More Info") { info() } }
        Divider()
        if title.type == .show {
            let all = title.episodes.allSatisfy(\.watched)
            Button(all ? "Mark Show as Unwatched" : "Mark Show as Watched") { lib.setWatched(title.episodes, !all) }
        } else {
            Button(title.item.watched ? "Mark as Unwatched" : "Mark as Watched") { lib.setWatched([title.item], !title.item.watched) }
        }
        Button("Show in Finder") { lib.reveal(title.item) }
        Divider()
        Button(title.type == .show ? "Move Show to Trash…" : "Move to Trash…", role: .destructive) { trash() }
    }
}

/// Floating remote for whatever IINA is playing.
struct NowPlayingBar: View {
    @Environment(Library.self) private var lib
    @State private var scrub: Double?

    var body: some View {
        let p = lib.player
        if let it = p.current {
            HStack(spacing: 16) {
                Artwork(item: it, preferFrame: true)
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("NOW PLAYING").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(Color.accent)
                        Spacer()
                        Text("\(clock(scrub ?? p.position)) / \(clock(p.duration))")
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.dim)
                    }
                    Text(it.kind == .episode ? "\(it.title) · \(it.epLabel)" : it.title)
                        .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Slider(value: Binding(get: { scrub ?? p.position }, set: { scrub = $0 }), in: 0...max(1, p.duration)) { editing in
                        if !editing, let s = scrub { p.seek(to: s); scrub = nil }
                    }
                    .controlSize(.mini)
                    .tint(Color.accent)
                }
                .frame(width: 360)
                HStack(spacing: 6) {
                    RemoteButton(icon: "gobackward.10", help: "Back 10 seconds") { p.seek(by: -10) }
                    RemoteButton(icon: p.paused ? "play.fill" : "pause.fill", help: p.paused ? "Play" : "Pause", big: true) { p.togglePause() }
                    RemoteButton(icon: "goforward.10", help: "Forward 10 seconds") { p.seek(by: 10) }
                    if it.kind == .episode, lib.episode(after: it) != nil {
                        RemoteButton(icon: "forward.end.fill", help: "Next episode") { if let n = lib.episode(after: it) { lib.play(n) } }
                    }
                    Divider().frame(height: 24).padding(.horizontal, 4)
                    RemoteButton(icon: "macwindow", help: "Show player") { p.bringPlayerForward() }
                    RemoteButton(icon: "xmark", help: "Stop and close player") { p.stop() }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color(white: 0.11).opacity(0.96), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.6), radius: 24, y: 8)
        }
    }
}

struct RemoteButton: View {
    let icon: String
    let help: String
    var big = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: big ? 18 : 14, weight: .semibold))
            .frame(width: big ? 40 : 32, height: big ? 40 : 32)
            .background(Color.white.opacity(hover ? 0.14 : (big ? 0.08 : 0)), in: Circle())
            .contentShape(Circle())
            .onHover { hover = $0 }
            .onTapGesture(perform: action)
            .help(help)
    }
}

/// Audio/subtitle picker on the detail screen. Changing it saves a rule for this file's track pattern.
struct TrackPanel: View {
    let item: Item
    let isShow: Bool
    @Environment(Library.self) private var lib

    var body: some View {
        let c = lib.trackChoice(item)
        let audio = c.audio ?? item.audioTracks.first(where: \.isDefault) ?? item.audioTracks.first
        let sub: Track? = c.subOff ? nil : (c.sub ?? (c.source == .fileDefault ? item.subTracks.first(where: \.isDefault) : nil))
        let sameCount = lib.items.filter { $0.trackSignature == item.trackSignature }.count
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(isShow ? "TRACKS · \(item.epLabel)" : "TRACKS").font(.system(size: 11, weight: .bold)).tracking(1).foregroundStyle(Color.dim)
                    .frame(width: 110, alignment: .leading)
                picker("Audio", icon: "speaker.wave.2.fill", tracks: item.audioTracks, selected: audio, allowOff: false) { t in
                    save(audio: t, sub: sub, subOff: sub == nil && c.subOff)
                }
                picker("Subtitles", icon: "captions.bubble.fill", tracks: item.subTracks, selected: sub, allowOff: true) { t in
                    save(audio: audio, sub: t, subOff: t == nil)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: icon(c.source)).foregroundStyle(c.source == .unsure ? Color.yellow : Color.accent)
                Text(c.source == .fileDefault ? "Using the file’s own default tracks." : c.note)
                    .foregroundStyle(c.source == .unsure ? Color.yellow : Color.dim)
                if c.source == .pattern || c.source == .show {
                    if c.source == .pattern && sameCount > 1 {
                        Text("Applies to \(sameCount) files with this pattern.").foregroundStyle(Color.dim)
                    }
                    Text("Reset").foregroundStyle(Color.accent).underline().onTapGesture { lib.clearTrackRule(item); apply() }
                } else if c.source != .unsure {
                    Text("Change either one and Reel will use your choice for this track pattern from now on.")
                        .foregroundStyle(Color.dim.opacity(0.7))
                }
            }
            .font(.system(size: 12))
        }
        .padding(14)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(c.source == .unsure ? Color.yellow.opacity(0.5) : Color.white.opacity(0.06)))
    }

    private func save(audio: Track?, sub: Track?, subOff: Bool) {
        lib.setTrackRule(item, audio: audio, sub: sub, subOff: subOff)
        apply()
    }

    private func apply() {
        if lib.player.current?.id == item.id { lib.player.applyTracks(lib.trackChoice(item)) }
    }

    /// "English · Dialogue", or "English (track 2)" when several tracks would read the same.
    private func short(_ t: Track, among all: [Track]) -> String {
        func name(_ x: Track) -> String { x.title.isEmpty || x.title.lowercased() == x.language.lowercased() ? x.language : "\(x.language) · \(x.title)" }
        let n = name(t)
        return all.filter { name($0) == n }.count > 1 ? "\(n) (track \(t.n))" : n
    }

    private func icon(_ s: TrackSource) -> String {
        switch s {
        case .pattern, .show: "checkmark.seal.fill"
        case .auto: "wand.and.stars"
        case .unsure: "exclamationmark.triangle.fill"
        case .fileDefault: "doc"
        }
    }

    private func picker(_ name: String, icon: String, tracks: [Track], selected: Track?, allowOff: Bool,
                        choose: @escaping (Track?) -> Void) -> some View {
        Menu {
            if allowOff {
                Button { choose(nil) } label: { if selected == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") } }
                Divider()
            }
            ForEach(tracks) { t in
                Button { choose(t) } label: {
                    if t.n == selected?.n { Label("\(t.n). \(t.label)", systemImage: "checkmark") } else { Text("\(t.n). \(t.label)") }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(Color.dim)
                Text(selected.map { short($0, among: tracks) } ?? "Off")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.dim)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(tracks.isEmpty)
        .help(name)
    }
}
