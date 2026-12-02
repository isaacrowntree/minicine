import SwiftUI

extension Color {
    static let bg = Color(red: 11 / 255, green: 11 / 255, blue: 13 / 255)
    static let panel = Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255)
    static let accent = Color(red: 232 / 255, green: 180 / 255, blue: 76 / 255)
    static let dim = Color(red: 154 / 255, green: 154 / 255, blue: 163 / 255)
}

enum Tab: String, CaseIterable, Identifiable {
    case home = "Home", movie = "Movies", show = "Shows", video = "Other videos"
    var id: String { rawValue }
}

struct Cell: Hashable { let r: Int; let c: Int }

/// Offscreen rendering (README/blog screenshots): plain stacks instead of scroll views and text fields.
extension EnvironmentValues { @Entry var reelStatic = false }

/// A ScrollView, or (when rendering offscreen) its content laid out plainly and clipped.
struct MaybeScroll<Content: View>: View {
    let axis: Axis.Set
    var staticHeight: CGFloat? = nil   // horizontal rows: their height, so the overflow can be clipped
    @ViewBuilder let content: () -> Content
    @Environment(\.reelStatic) private var isStatic
    var body: some View {
        if isStatic, let h = staticHeight {
            Color.clear.frame(height: h).overlay(alignment: .topLeading) { content().fixedSize() }.clipped()
        } else if isStatic {
            Color.clear.overlay(alignment: .topLeading) { content().fixedSize(horizontal: false, vertical: true) }.clipped()
        } else {
            ScrollView(axis) { content() }.scrollIndicators(.hidden)
        }
    }
}

struct NavRow: Identifiable {
    let id: Int
    let header: String?
    let titles: [Title]
    let strip: Bool
}

// MARK: - Root

struct ContentView: View {
    @Environment(Library.self) private var lib
    @State private var tab: Tab = .home
    @State private var query = ""
    @State private var detail: Title?
    @State private var lastFocus: Cell?
    @State private var size = CGSize(width: 1400, height: 900)
    @State private var trashing: Title?
    @FocusState private var focus: Cell?
    @FocusState private var searchFocused: Bool
    @Environment(\.reelStatic) private var isStatic

    private var pad: CGFloat { max(28, size.width * 0.04) }
    private var gap: CGFloat { 12 }
    private var cardW: CGFloat { min(340, max(220, size.width * 0.19)) }
    private var cols: Int { max(1, Int((size.width - 2 * pad + gap) / (cardW + gap))) }
    private var gridCardW: CGFloat { (size.width - 2 * pad - CGFloat(cols - 1) * gap) / CGFloat(cols) }

    var body: some View {
        let built = buildRows()
        ZStack(alignment: .top) {
            Color.bg
            ScrollViewReader { proxy in
                MaybeScroll(axis: .vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        Group {
                            if let h = built.hero {
                                HeroView(title: h, pad: pad, height: min(size.height * 0.72, size.width * 0.52),
                                         play: { lib.play(h.item) }, info: { open(h) })
                            } else {
                                Color.clear.frame(height: 84)
                            }
                        }
                        .id("top")
                        if built.rows.isEmpty { emptyState }
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(built.rows) { row in rowView(row) }
                        }
                        .padding(.top, built.hero == nil ? 0 : -60)
                    }
                    .padding(.bottom, 60)
                }
                .onChange(of: focus) { _, f in
                    guard let f else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        if f.r == 0 && built.hero != nil { proxy.scrollTo("top", anchor: .top) }
                        proxy.scrollTo(f, anchor: nil)
                    }
                }
                .onChange(of: tab) { _, _ in proxy.scrollTo("top", anchor: .top) }
            }
            topBar
            if let d = detail {
                DetailView(title: lib.titles.first { $0.id == d.id } ?? d, close: closeDetail, trash: { trashing = $0 })
                    .transition(.opacity)
            }
            VStack(spacing: 12) {
                Spacer()
                if let t = lib.toast { Toast(text: t).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if lib.player.isActive && detail == nil { NowPlayingBar().transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(.bottom, 24)
        }
        .animation(.easeOut(duration: 0.18), value: detail?.id)
        .animation(.easeOut(duration: 0.2), value: lib.toast)
        .animation(.easeOut(duration: 0.2), value: lib.player.isActive)
        .confirmationDialog("Move “\(trashing?.displayTitle ?? "")” to the Trash?", isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }), presenting: trashing) { t in
            Button("Move to Trash", role: .destructive) {
                if detail?.id == t.id { closeDetail() }
                lib.trash(t.type == .show ? t.episodes : [t.item])
            }
        } message: { t in Text(lib.trashDescription(t.type == .show ? t.episodes : [t.item])) }
        .ignoresSafeArea()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onMoveCommand { move($0, built.rows) }
        .onExitCommand {
            if detail != nil { closeDetail() }
            else if !query.isEmpty { query = ""; focus = Cell(r: 0, c: 0) }
        }
        .onKeyPress("/") { searchFocused = true; return .handled }
        .onChange(of: lib.loaded) { _, _ in if focus == nil { focus = Cell(r: 0, c: 0) } }
        .onAppear { if lib.loaded { focus = Cell(r: 0, c: 0) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in lib.refreshResume() }
    }

    // MARK: Rows

    private func buildRows() -> (hero: Title?, rows: [NavRow]) {
        let all = lib.titles
        var sections: [(String, [Title], Bool)] = []
        let resumeRow = "Continue watching"
        var hero: Title?
        if !query.isEmpty {
            let q = query.lowercased()
            let hits = all.filter {
                ($0.title + " " + ($0.meta?.tmdbTitle ?? "") + " " + ($0.type == .show ? "" : $0.item.url.lastPathComponent))
                    .lowercased().contains(q)
            }
            sections = [("Results for “\(query)”", hits, false)]
        } else if tab != .home {
            let type: TitleType = tab == .movie ? .movie : tab == .show ? .show : .video
            sections = [(tab.rawValue, all.filter { $0.type == type }.sorted { $0.added > $1.added }, false)]
        } else {
            let cont = all.filter { $0.item.inProgress || ($0.type == .show && $0.played != nil && !$0.item.watched && $0.episodes.contains(where: \.watched)) }.sorted { ($0.played ?? .distantPast) > ($1.played ?? .distantPast) }
            let features = all.filter { $0.type != .video }
            let recent = features.sorted { $0.added > $1.added }
            hero = cont.first ?? recent.first ?? all.first
            let fancy = features.filter { $0.item.fancy }
            sections = [
                (resumeRow, cont, true),
                ("Recently added", Array(recent.prefix(20)), true),
                ("Shows", recent.filter { $0.type == .show }, true),
                ("Movies", recent.filter { $0.type == .movie }, true),
                ("4K & HDR", fancy.count >= 2 ? fancy : [], true),
                ("Other videos", all.filter { $0.type == .video }.sorted { $0.added > $1.added }, true),
            ]
        }
        var rows: [NavRow] = []
        for (name, list, strip) in sections where !list.isEmpty {
            if strip {
                rows.append(NavRow(id: rows.count, header: name, titles: list, strip: true))
            } else {
                for (i, start) in stride(from: 0, to: list.count, by: cols).enumerated() {
                    rows.append(NavRow(id: rows.count, header: i == 0 ? name : nil,
                                       titles: Array(list[start..<min(start + cols, list.count)]), strip: false))
                }
            }
        }
        return (hero, rows)
    }

    @ViewBuilder private func rowView(_ row: NavRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let h = row.header {
                Text(h).font(.system(size: 19, weight: .semibold)).padding(.horizontal, pad)
                    .padding(.top, row.strip ? 0 : 8)
            }
            if row.strip {
                MaybeScroll(axis: .horizontal, staticHeight: cardW * 9 / 16 + 50) {
                    HStack(spacing: gap) {
                        ForEach(Array(row.titles.enumerated()), id: \.element.id) { c, t in
                            card(t, Cell(r: row.id, c: c), width: cardW)
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.vertical, 12)
                }
            } else {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(Array(row.titles.enumerated()), id: \.element.id) { c, t in
                        card(t, Cell(r: row.id, c: c), width: gridCardW)
                    }
                }
                .padding(.horizontal, pad)
                .padding(.vertical, 10)
            }
        }
        .padding(.bottom, row.strip ? 22 : 4)
    }

    private func card(_ t: Title, _ cell: Cell, width: CGFloat) -> some View {
        CardView(title: t, width: width, focused: focus == cell, play: { focus = cell; lib.play(t.item) }, details: { focus = cell; open(t) })
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: cell)
            .onTapGesture { focus = cell; open(t) }
            .onKeyPress(.return) { lib.play(t.item); return .handled }
            .onKeyPress(.space) { open(t); return .handled }
            .onKeyPress("i") { open(t); return .handled }
            .contextMenu { TitleMenu(title: t, info: { open(t) }, trash: { trashing = t }) }
            .id(cell)
    }

    private var emptyState: some View {
        Text(lib.loaded ? (query.isEmpty ? "No videos found in \(lib.roots.map { $0.path.replacingOccurrences(of: Paths.home.path, with: "~") }.joined(separator: ", "))." : "Nothing matches “\(query)”.") : "Scanning your folders…")
            .foregroundStyle(Color.dim)
            .frame(maxWidth: .infinity)
            .padding(.top, size.height * 0.3)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 26) {
            Text("REEL").font(.system(size: 20, weight: .heavy)).tracking(3.5).foregroundStyle(Color.accent)
            HStack(spacing: 20) {
                ForEach(Tab.allCases) { t in
                    Text(t.rawValue)
                        .font(.system(size: 14, weight: tab == t && query.isEmpty ? .semibold : .regular))
                        .foregroundStyle(tab == t && query.isEmpty ? Color.white : Color.dim)
                        .contentShape(Rectangle())
                        .onTapGesture { query = ""; tab = t; focus = Cell(r: 0, c: 0) }
                }
            }
            Spacer()
            if lib.scanning { ProgressView().controlSize(.small) }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                if isStatic { Text("Search").foregroundStyle(Color.dim).frame(maxWidth: .infinity, alignment: .leading) } else {
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { searchFocused = false; focus = Cell(r: 0, c: 0); return .handled }
                    .onSubmit { searchFocused = false; focus = Cell(r: 0, c: 0) }
                }
                Text("/").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.dim)
                    .padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.dim.opacity(0.5)))
                    .opacity(searchFocused || !query.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(width: 240)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(searchFocused ? Color.accent : Color.white.opacity(0.12)))
        }
        .padding(.leading, 86)
        .padding(.trailing, pad)
        .padding(.top, 14)
        .padding(.bottom, 26)
        .background(LinearGradient(colors: [Color.bg.opacity(0.96), Color.bg.opacity(0)], startPoint: .top, endPoint: .bottom))
    }

    // MARK: Navigation

    private func move(_ d: MoveCommandDirection, _ rows: [NavRow]) {
        guard detail == nil, !searchFocused, !rows.isEmpty else { return }
        guard let f = focus, f.r < rows.count else { focus = Cell(r: 0, c: 0); return }
        var r = f.r, c = f.c
        switch d {
        case .left: c = max(0, c - 1)
        case .right: c = min(rows[r].titles.count - 1, c + 1)
        case .up:
            if r == 0 { searchFocused = true; focus = nil; return }
            r -= 1
        case .down: r = min(rows.count - 1, r + 1)
        @unknown default: break
        }
        c = min(c, rows[r].titles.count - 1)
        focus = Cell(r: r, c: c)
    }

    private func open(_ t: Title) {
        lastFocus = focus
        detail = t
    }

    private func closeDetail() {
        detail = nil
        let f = lastFocus
        DispatchQueue.main.async { focus = f ?? Cell(r: 0, c: 0) }
    }
}

// MARK: - Card

struct CardAction: View {
    let label: String
    let icon: String
    let primary: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold))
            Text(label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .foregroundStyle(primary ? Color.black : Color.white)
        .background(primary ? (hover ? Color.accent : Color.white) : Color.white.opacity(hover ? 0.32 : 0.2), in: Capsule())
        .contentShape(Capsule())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

struct CardView: View {
    let title: Title
    let width: CGFloat
    let focused: Bool
    let play: () -> Void
    let details: () -> Void
    @State private var hover = false

    var body: some View {
        let it = title.item
        VStack(alignment: .leading, spacing: 6) {
            Artwork(item: it, meta: title.meta)
                .frame(width: width, height: width * 9 / 16)
                .overlay(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .bottom, endPoint: .center))
                .overlay(alignment: .bottomLeading) {
                    Text(title.displayTitle)
                        .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .shadow(color: .black, radius: 3)
                        .opacity(hover || focused ? 0 : 1)
                        .padding(.horizontal, 10).padding(.bottom, it.inProgress ? 11 : 9)
                }
                .overlay(alignment: .topLeading) {
                    if it.fancy { Badges(item: it, max: 2, solid: true).padding(8) }
                }
                .overlay(alignment: .topTrailing) {
                    if allWatched { WatchedTick().padding(8) }
                }
                .overlay {
                    if hover || focused {
                        ZStack {
                            Color.black.opacity(0.35)
                            HStack(spacing: 8) {
                                CardAction(label: title.playLabel, icon: "play.fill", primary: true, action: play)
                                CardAction(label: "Details", icon: "info.circle", primary: false, action: details)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if it.inProgress { ProgressBar(value: it.progress) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accent, lineWidth: focused ? 3 : 0))
                .shadow(color: .black.opacity(hover || focused ? 0.6 : 0), radius: 14, y: 6)
            HStack {
                Text(hover || focused ? title.displayTitle : leftText).lineLimit(1)
                    .foregroundStyle(hover || focused ? Color.white : Color.dim)
                Spacer()
                Text(rightText).lineLimit(1)
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.dim)
            .padding(.horizontal, 2)
        }
        .frame(width: width)
        .scaleEffect(hover || focused ? 1.045 : 1)
        .zIndex(hover || focused ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: hover || focused)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var allWatched: Bool {
        title.type == .show ? title.episodes.allSatisfy(\.watched) : title.item.watched
    }

    private var leftText: String {
        if title.type == .show {
            let w = title.episodes.filter(\.watched).count
            return "\(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")" + (w > 0 && w < title.episodes.count ? " · \(w) watched" : "")
        }
        return title.displayYear.map(String.init) ?? ""
    }
    private var rightText: String {
        let it = title.item
        let left = it.inProgress ? "\(formatDuration(it.probe.duration - it.resume)) left" : nil
        if title.type == .show { return it.inProgress || title.played != nil ? it.epLabel : "" }
        return left ?? formatDuration(it.probe.duration)
    }
}

struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.22))
                Rectangle().fill(Color.accent).frame(width: g.size.width * value)
            }
        }
        .frame(height: 3)
    }
}

struct Badges: View {
    let item: Item
    var max = 9
    var solid = false
    var body: some View {
        HStack(spacing: 5) {
            ForEach(item.badges.prefix(max), id: \.self) { b in
                let hdr = b.contains("HDR") || b.contains("HLG") || b.contains("DOLBY")
                Text(b)
                    .font(.system(size: 10.5, weight: .bold)).tracking(0.4)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .foregroundStyle(hdr ? Color.accent : Color.white.opacity(0.9))
                    .background(solid ? Color.black.opacity(0.6) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(hdr ? Color.accent : Color.white.opacity(0.3)))
            }
        }
    }
}

struct MetaLine: View {
    let title: Title
    var full = false
    var body: some View {
        HStack(spacing: 10) {
            if let y = title.displayYear { Text(String(y)) }
            if let r = title.meta?.rating, r > 0 { Text("★ \(String(format: "%.1f", r))") }
            if title.type == .show { Text("\(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")") }
            else { Text(formatDuration(title.item.probe.duration)) }
            Badges(item: title.item)
            if full, let g = title.meta?.genres, !g.isEmpty { Text(g.prefix(3).joined(separator: ", ")) }
        }
        .font(.system(size: 13))
        .foregroundStyle(Color.dim)
    }
}

struct Pill: View {
    let label: String
    var icon: String?
    var primary = false
    var focused = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon).font(.system(size: 14, weight: .bold)) }
            Text(label)
        }
        .font(.system(size: 15, weight: .semibold))
        .padding(.horizontal, 22).padding(.vertical, 10)
        .foregroundStyle(primary ? (focused || hover ? Color.black : Color.black) : Color.white)
        .background(primary ? (focused || hover ? Color.accent : Color.white) : Color.white.opacity(focused || hover ? 0.28 : 0.15),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accent, lineWidth: focused && !primary ? 2 : 0))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: action)
    }
}

struct Toast: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.1)))
            .shadow(radius: 20)
    }
}

// MARK: - Hero

struct HeroView: View {
    let title: Title
    let pad: CGFloat
    let height: CGFloat
    let play: () -> Void
    let info: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(item: title.item, meta: title.meta)
                .frame(height: height).frame(maxWidth: .infinity).clipped()
            LinearGradient(stops: [.init(color: Color.bg.opacity(0.94), location: 0), .init(color: Color.bg.opacity(0.55), location: 0.38),
                                   .init(color: .clear, location: 0.68)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: Color.bg, location: 0), .init(color: .clear, location: 0.45)], startPoint: .bottom, endPoint: .top)
            VStack(alignment: .leading, spacing: 14) {
                if let logo = title.meta?.logoURL {
                    LogoImage(url: logo).frame(maxWidth: 440, maxHeight: 150, alignment: .bottomLeading)
                } else {
                    Text(title.displayTitle).font(.system(size: 58, weight: .bold)).tracking(-1).lineLimit(2)
                }
                MetaLine(title: title)
                if let o = title.meta?.overview {
                    Text(o).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
                        .frame(maxWidth: 560, alignment: .leading)
                }
                HStack(spacing: 10) {
                    Pill(label: title.playLabel, icon: "play.fill", primary: true, action: play)
                    Pill(label: "More info", icon: "info.circle", action: info)
                }
                .padding(.top, 6)
            }
            .padding(.leading, pad)
            .padding(.bottom, 100)
        }
        .frame(height: height)
    }
}

// MARK: - Detail

struct DetailView: View {
    let title: Title
    let close: () -> Void
    let trash: (Title) -> Void
    var renderWidth: CGFloat? = nil   // offscreen rendering: just the content, no overlay
    @Environment(Library.self) private var lib
    @FocusState private var f: Int?   // -1 = primary button, 0... = episodes
    @State private var contentHeight: CGFloat = 700

    var body: some View {
        if let w = renderWidth { content(width: w).frame(width: w).background(Color.panel) } else { overlay }
    }

    private var overlay: some View {
        GeometryReader { geo in
            let w = min(1020, geo.size.width - 60)
            ZStack {
                Color.black.opacity(0.75).onTapGesture(perform: close)
                ScrollView {
                    content(width: w)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: w, height: min(contentHeight, geo.size.height - 70))
                .background(Color.panel)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.08)))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .frame(width: 34, height: 34).background(Color.black.opacity(0.65), in: Circle())
                        .contentShape(Circle()).onTapGesture(perform: close).padding(14)
                        .help("Close (Esc)")
                }
                .shadow(color: .black.opacity(0.8), radius: 50, y: 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            DispatchQueue.main.async { f = title.type == .show ? (title.episodes.firstIndex(of: title.item) ?? 0) : -1 }
        }
        .onMoveCommand { d in
            let n = title.type == .show ? title.episodes.count : 0
            switch d {
            case .down: f = n == 0 ? -1 : min(n - 1, (f ?? -1) + 1)
            case .up: f = max(-1, (f ?? 0) - 1)
            default: break
            }
        }
        .onExitCommand(perform: close)
    }

    private func content(width: CGFloat) -> some View {
        let it = title.item
        return VStack(alignment: .leading, spacing: 0) {
            hero(it, height: width * 0.48)
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 14) {
                        MetaLine(title: title, full: false)
                        if let o = title.meta?.overview {
                            Text(o).font(.system(size: 16)).lineSpacing(3).foregroundStyle(.white.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if it.inProgress { resumeLine(it) }
                        if it.audioTracks.count > 1 || !it.subTracks.isEmpty {
                            TrackPanel(item: it, isShow: title.type == .show).padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    facts(it).frame(width: 270, alignment: .leading)
                }
                if title.type == .show { episodes }
            }
            .padding(.horizontal, 40)
            .padding(.top, 4)
            .padding(.bottom, 40)
        }
    }

    // Artwork, logo, and the two things you came here to do.
    private func hero(_ it: Item, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(item: it, meta: title.meta).frame(height: height).frame(maxWidth: .infinity).clipped()
            LinearGradient(stops: [.init(color: Color.panel, location: 0), .init(color: Color.panel.opacity(0.6), location: 0.25),
                                   .init(color: .clear, location: 0.6)], startPoint: .bottom, endPoint: .top)
            LinearGradient(stops: [.init(color: Color.panel.opacity(0.7), location: 0), .init(color: .clear, location: 0.55)],
                           startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 16) {
                if let logo = title.meta?.logoURL {
                    LogoImage(url: logo).frame(maxWidth: 400, maxHeight: 120, alignment: .bottomLeading)
                } else {
                    Text(title.displayTitle).font(.system(size: 42, weight: .bold)).tracking(-0.5).lineLimit(2)
                }
                if title.type == .show {
                    Text(episodeHeadline(it)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
                HStack(spacing: 10) {
                    Pill(label: title.playLabel, icon: "play.fill", primary: true, focused: f == -1) { lib.play(it) }
                        .focusable().focusEffectDisabled().focused($f, equals: -1)
                        .onKeyPress(.return) { lib.play(it); return .handled }
                    if it.inProgress {
                        Pill(label: "From the start", icon: "arrow.counterclockwise") { lib.play(it, fromStart: true) }
                    }
                    Menu {
                        TitleMenu(title: title, info: nil, trash: { trash(title) })
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)).frame(width: 42, height: 42)
                            .background(Color.white.opacity(0.15), in: Circle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("More")
                }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 22)
        }
        .frame(height: height)
    }

    private func episodeHeadline(_ it: Item) -> String {
        let name = title.meta?.episode(it.season, it.episode)?.name
        let lead = it.inProgress ? "Continue" : title.played != nil ? "Up next" : "Start with"
        return "\(lead)  ·  \(it.epLabel)" + (name.map { "  ·  \($0)" } ?? "")
    }

    private func resumeLine(_ it: Item) -> some View {
        HStack(spacing: 12) {
            ProgressBar(value: it.progress).frame(width: 160).clipShape(Capsule())
            Text("\(clock(it.resume)) of \(clock(it.probe.duration)) · \(formatDuration(it.probe.duration - it.resume)) left")
                .font(.system(size: 13).monospacedDigit()).foregroundStyle(Color.dim)
        }
    }

    // Right-hand column of plain facts.
    private func facts(_ it: Item) -> some View {
        let audio = it.audioTracks.first
        let video = ([it.res == "4K" ? "4K" : "\(it.probe.height)p", it.probe.hdr == "DV" ? "Dolby Vision" : it.probe.hdr]
            .filter { !$0.isEmpty } + ["\(it.probe.bitDepth)-bit \(it.codecName)"]).joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 11) {
            if let c = title.meta?.cast, !c.isEmpty { Fact(label: "Cast", value: c.prefix(3).joined(separator: ", ")) }
            if let d = title.meta?.director, !d.isEmpty { Fact(label: "Director", value: d.prefix(2).joined(separator: ", ")) }
            if let g = title.meta?.genres, !g.isEmpty { Fact(label: "Genres", value: g.prefix(3).joined(separator: ", ")) }
            Fact(label: "Video", value: video)
            if let a = audio, it.audioTracks.count == 1 && it.subTracks.isEmpty {
                Fact(label: "Audio", value: "\(a.language) \(a.channels >= 6 ? (a.channels >= 8 ? "7.1" : "5.1") : "stereo")")
            }
            if title.type == .show {
                let w = title.episodes.filter(\.watched).count
                Fact(label: "In your library", value: "\(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")" + (w > 0 ? " · \(w) watched" : ""))
            } else {
                Fact(label: "File", value: "\(it.url.pathExtension.uppercased()) · \(ByteCountFormatter.string(fromByteCount: it.size, countStyle: .file))",
                     link: ("Show in Finder", { lib.reveal(it) }))
            }
        }
    }

    private var episodes: some View {
        let seasons = Set(title.episodes.compactMap(\.season))
        let summary = seasons.count > 1 ? "\(seasons.count) seasons · \(title.episodes.count) episodes"
            : "Season \(seasons.first ?? 1) · \(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Episodes").font(.system(size: 20, weight: .semibold))
                Text(summary).font(.system(size: 13)).foregroundStyle(Color.dim)
            }
            VStack(spacing: 6) {
                ForEach(Array(title.episodes.enumerated()), id: \.element.id) { i, e in
                    EpisodeRow(item: e, meta: title.meta?.episode(e.season, e.episode), focused: f == i)
                        .focusable().focusEffectDisabled().focused($f, equals: i)
                        .onTapGesture { lib.play(e) }
                        .onKeyPress(.return) { lib.play(e); return .handled }
                        .contextMenu {
                            Button("Play") { lib.play(e) }
                            if e.inProgress { Button("Play from the Start") { lib.play(e, fromStart: true) } }
                            Button(e.watched ? "Mark as Unwatched" : "Mark as Watched") { lib.setWatched([e], !e.watched) }
                            Divider()
                            Button("Show in Finder") { lib.reveal(e) }
                        }
                }
            }
        }
    }
}

struct Fact: View {
    let label: String
    let value: String
    var link: (String, () -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundStyle(Color.dim)
            Text(value).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.92)).fixedSize(horizontal: false, vertical: true)
            if let link {
                Text(link.0).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.accent)
                    .onTapGesture(perform: link.1).padding(.top, 2)
            }
        }
    }
}

struct EpisodeRow: View {
    let item: Item
    let meta: EpisodeMeta?
    let focused: Bool
    @State private var hover = false
    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Text("\(item.episode ?? 0)").font(.system(size: 24, weight: .light)).foregroundStyle(Color.dim)
                .frame(width: 34)
            EpisodeImage(item: item, still: meta?.still.flatMap(URL.init(string:)))
                .frame(width: 200, height: 112)
                .overlay {
                    if hover || focused {
                        Image(systemName: "play.fill").font(.system(size: 18, weight: .bold))
                            .frame(width: 44, height: 44).background(Color.black.opacity(0.6), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                    }
                }
                .overlay(alignment: .bottom) { if item.inProgress { ProgressBar(value: item.progress) } }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(meta?.name.isEmpty == false ? meta!.name : "Episode \(item.episode ?? 0)")
                        .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if item.watched { WatchedTick(size: 14) }
                    Spacer(minLength: 8)
                    Text(item.inProgress ? "\(formatDuration(item.probe.duration - item.resume)) left" : formatDuration(item.probe.duration))
                        .font(.system(size: 13).monospacedDigit()).foregroundStyle(Color.dim)
                }
                if let o = meta?.overview {
                    Text(o).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(focused || hover ? 0.06 : 0.02), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accent, lineWidth: focused ? 2 : 0))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
