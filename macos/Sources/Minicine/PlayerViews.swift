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
        PlayOnTVMenu(item: title.item)
        SendToDeviceMenu(items: title.type == .show ? title.episodes : [title.item], title: title.displayTitle)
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
                        Image(systemName: "waveform").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.accent)
                            .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: !p.paused)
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
            .glass(in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1)))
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
            .animation(Motion.snappy, value: hover)
            .onHover { hover = $0 }
            .modifier(Pressable(action: action))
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                picker("Audio", icon: "speaker.wave.2.fill", tracks: item.audioTracks, selected: audio, allowOff: false) { t in
                    save(audio: t, sub: sub, subOff: sub == nil && c.subOff)
                }
                picker("Subtitles", icon: "captions.bubble.fill", tracks: item.subTracks, selected: sub, allowOff: true) { t in
                    save(audio: audio, sub: t, subOff: t == nil)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: icon(c.source)).foregroundStyle(c.source == .unsure ? Color.yellow : Color.accent)
                Text(status(c, sameCount: sameCount)).foregroundStyle(c.source == .unsure ? Color.yellow : Color.dim)
                if c.source == .pattern || c.source == .show {
                    Text("Reset").foregroundStyle(Color.accent).onTapGesture { lib.clearTrackRule(item); apply() }
                }
            }
            .font(.system(size: 12))
            .help("Changing audio or subtitles here (or in IINA while it plays) sets them for every file with the same set of tracks.")
        }
    }

    private func status(_ c: TrackChoice, sameCount: Int) -> String {
        switch c.source {
        case .fileDefault: return "File defaults"
        case .auto: return c.note
        case .unsure: return c.note
        case .pattern: return sameCount > 1 ? "Your choice · used for \(sameCount) files with these tracks" : "Your choice · used for files with these tracks"
        case .show: return "Your choice for this show"
        }
    }

    private func save(audio: Track?, sub: Track?, subOff: Bool) {
        lib.setTrackRule(item, audio: audio, sub: sub, subOff: subOff)
        apply()
    }

    private func apply() {
        if lib.player.current?.id == item.id { lib.player.applyTracks(lib.trackChoice(item), for: item) }
    }

    /// "English · Full Dialogue", or "English (track 2)" when several tracks would read the same.
    /// A track's own title is shown only when it says what kind of track it is, not release-group noise.
    private func short(_ t: Track, among all: [Track]) -> String {
        func name(_ x: Track) -> String {
            let kind = x.title.range(of: #"full|dialog|sign|song|forced|sdh|\bcc\b|commentary|dub|alternate|descriptive|honorific|lyrics"#,
                                     options: [.regularExpression, .caseInsensitive]) != nil
            return kind ? "\(x.language) · \(x.title)" : x.language
        }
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
                Text(name).foregroundStyle(Color.dim)
                Text(selected.map { short($0, among: tracks) } ?? "Off")
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 190, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.dim)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(tracks.isEmpty)
        .help(name)
    }
}

/// "Play on TV ▸": the TVs Minicine has found (go2tv does the sending).
struct PlayOnTVMenu: View {
    let item: Item
    var body: some View {
        Menu("Play on TV") { PlayOnTVItems(item: item) }
    }
}

/// The TVs to choose from, for a menu.
struct PlayOnTVItems: View {
    let item: Item
    @Environment(Library.self) private var lib
    private var casting: Casting { .shared }
    var body: some View {
        if casting.devices.isEmpty {
            Text(casting.searching ? "Looking for TVs…" : "No TVs found")
        }
        ForEach(casting.devices) { tv in
            Button(tv.name, systemImage: "tv") { casting.cast(item, to: tv, lib: lib) }
        }
        Divider()
        if let a = casting.active { Button("Stop Playing on \(a.tv)") { casting.stop() } }
        Button("Look for TVs Again") { casting.search(force: true) }
        SettingsLink { Text("Add a TV by Address…") }
    }
}

/// A TV button (on episode rows): opens the list of TVs to send this video to.
struct CastButton: View {
    let item: Item
    @State private var hover = false
    var body: some View {
        Menu { PlayOnTVItems(item: item) } label: {
            Image(systemName: "tv")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(hover ? 0.16 : 0.08), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { hover = $0 }
        .onAppear { Casting.shared.search() }
        .help("Play on TV")
        .accessibilityLabel("Play on TV")
    }
}

extension Casting {
    /// What the TV bar says the TV is doing.
    func statusLine(now: Date = Date()) -> String {
        func t(_ s: Double) -> String {
            let s = Int(s)
            return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        }
        guard let c = current else { return "" }
        switch c.phase {
        case .preparing:
            return c.preparing
        case .waiting:
            let waited = askedAt.map { now.timeIntervalSince($0) } ?? 0
            if status?.state == "TRANSITIONING" { return "The TV is loading the video…" }
            return waited < 25
                ? "Waiting for the TV… If it asks whether to allow this Mac, choose Allow."
                : "Still waiting. Check the TV: allow this Mac if it asks, or it may not be able to play this file."
        case .started:
            guard let s = status else { return "Playing" }
            let time = s.duration > 0 ? " · \(t(s.position)) of \(t(s.duration))" : ""
            switch s.state {
            case "PLAYING": return "Playing" + time
            case "PAUSED_PLAYBACK": return "Paused" + time
            case "TRANSITIONING": return "Loading…" + time
            default: return "Stopped"
            }
        }
    }
}

/// Shown while something plays on a TV.
struct CastingBar: View {
    private var casting: Casting { .shared }
    var body: some View {
        if let a = casting.active {
            HStack(spacing: 12) {
                Image(systemName: "tv").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ON \(a.tv.uppercased())").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(Color.accent)
                    Text(a.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(casting.statusLine(now: ctx.date)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.dim)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let n = a.note { Text(n).font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(2) }
                }
                .frame(maxWidth: 380, alignment: .leading)
                if casting.started {
                    RemoteButton(icon: "gobackward.10", help: "Back 10 seconds") { casting.skip(forward: false) }
                    RemoteButton(icon: casting.status?.state == "PAUSED_PLAYBACK" ? "play.fill" : "pause.fill",
                                 help: "Pause or play") { casting.togglePause() }
                    RemoteButton(icon: "goforward.30", help: "Forward 30 seconds") { casting.skip(forward: true) }
                }
                RemoteButton(icon: "stop.fill", help: "Stop playing on the TV") { casting.stop() }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glass(in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1)))
        }
    }
}
