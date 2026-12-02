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

struct NavRow: Identifiable {
    let id: Int
    let header: String?
    let titles: [Title]
    let strip: Bool
    var clickPlays = false   // Continue watching: clicking the card resumes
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
                ScrollView(.vertical) {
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
                .scrollIndicators(.hidden)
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
                rows.append(NavRow(id: rows.count, header: name, titles: list, strip: true, clickPlays: name == resumeRow))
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
                ScrollView(.horizontal) {
                    HStack(spacing: gap) {
                        ForEach(Array(row.titles.enumerated()), id: \.element.id) { c, t in
                            card(t, Cell(r: row.id, c: c), width: cardW, clickPlays: row.clickPlays)
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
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

    private func card(_ t: Title, _ cell: Cell, width: CGFloat, clickPlays: Bool = false) -> some View {
        CardView(title: t, width: width, focused: focus == cell, play: { focus = cell; lib.play(t.item) })
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: cell)
            .onTapGesture { focus = cell; if clickPlays { lib.play(t.item) } else { open(t) } }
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
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { searchFocused = false; focus = Cell(r: 0, c: 0); return .handled }
                    .onSubmit { searchFocused = false; focus = Cell(r: 0, c: 0) }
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

struct CardView: View {
    let title: Title
    let width: CGFloat
    let focused: Bool
    let play: () -> Void
    @State private var hover = false
    @State private var hoverButton = false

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
                        Image(systemName: "play.fill")
                            .font(.system(size: width * 0.075, weight: .bold))
                            .foregroundStyle(hoverButton ? Color.black : Color.white)
                            .offset(x: width * 0.006)
                            .frame(width: width * 0.2, height: width * 0.2)
                            .background(hoverButton ? Color.accent : Color.black.opacity(0.55), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(hoverButton ? 0 : 0.85), lineWidth: 2))
                            .scaleEffect(hoverButton ? 1.08 : 1)
                            .contentShape(Circle())
                            .onHover { hoverButton = $0 }
                            .onTapGesture(perform: play)
                            .help(title.playLabel)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    }
                }
                .overlay(alignment: .bottom) {
                    if it.inProgress { ProgressBar(value: it.progress) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accent, lineWidth: focused ? 3 : 0))
                .shadow(color: .black.opacity(hover || focused ? 0.6 : 0), radius: 14, y: 6)
            HStack {
                Text(leftText)
                Spacer()
                Text(rightText)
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
        if hover || focused {   // say what ▶ / Return will do
            if title.type == .show { return it.inProgress ? "Resume \(it.epLabel) · \(left!)" : "Play \(it.epLabel)" }
            return it.inProgress ? "Resume · \(left!)" : "Play · \(formatDuration(it.probe.duration))"
        }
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
            if full, let r = title.meta?.rating { Text("★ \(String(format: "%.1f", r))") }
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
    @Environment(Library.self) private var lib
    @FocusState private var f: Int?   // -1 = primary button, 0... = episodes

    var body: some View {
        let it = title.item
        ZStack {
            Color.black.opacity(0.72).onTapGesture(perform: close)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        Artwork(item: it, meta: title.meta).frame(height: 460).frame(maxWidth: .infinity).clipped()
                        LinearGradient(stops: [.init(color: Color.panel, location: 0), .init(color: .clear, location: 0.55)],
                                       startPoint: .bottom, endPoint: .top)
                        VStack(alignment: .leading, spacing: 16) {
                            if let logo = title.meta?.logoURL {
                                LogoImage(url: logo).frame(maxWidth: 380, maxHeight: 130, alignment: .bottomLeading)
                            } else {
                                Text(title.displayTitle).font(.system(size: 40, weight: .bold)).lineLimit(2)
                            }
                            HStack(spacing: 10) {
                                Pill(label: title.playLabel, icon: "play.fill", primary: true, focused: f == -1) { lib.play(it) }
                                    .focusable().focusEffectDisabled().focused($f, equals: -1)
                                    .onKeyPress(.return) { lib.play(it); return .handled }
                                if it.inProgress {
                                    Pill(label: "From the start", icon: "arrow.counterclockwise") { lib.play(it, fromStart: true) }
                                }
                                Pill(label: "Show in Finder", icon: "folder") { lib.reveal(it) }
                                Menu {
                                    TitleMenu(title: title, info: nil, trash: { trash(title) })
                                } label: {
                                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold)).frame(width: 40, height: 40)
                                        .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            }
                        }
                        .padding(36)
                    }
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                            .frame(width: 34, height: 34).background(Color.black.opacity(0.7), in: Circle())
                            .contentShape(Circle()).onTapGesture(perform: close).padding(16)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        MetaLine(title: title, full: true)
                        if let o = title.meta?.overview {
                            Text(o).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85)).frame(maxWidth: 680, alignment: .leading)
                        }
                        if it.audioTracks.count > 1 || it.subTracks.count > 0 {
                            TrackPanel(item: it, isShow: title.type == .show)
                        }
                        if title.type != .show {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(it.techLine)
                                Text(it.url.path.replacingOccurrences(of: Paths.home.path, with: "~"))
                                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            }
                            .font(.system(size: 13)).foregroundStyle(Color.dim)
                        }
                        if title.type == .show { episodes }
                    }
                    .padding(.horizontal, 36).padding(.bottom, 36)
                }
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: 980)
            .background(Color.panel)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black, radius: 40)
            .padding(.vertical, 36).padding(.horizontal, 30)
        }
        .onAppear {
            DispatchQueue.main.async { f = title.type == .show ? (title.episodes.firstIndex(of: it) ?? 0) : -1 }
        }
        .onMoveCommand { d in
            let n = title.type == .show ? title.episodes.count : 0
            switch d {
            case .down: f = min(n - 1, (f ?? -1) + 1) < 0 ? -1 : min(n - 1, (f ?? -1) + 1)
            case .up: f = max(-1, (f ?? 0) - 1)
            default: break
            }
        }
        .onExitCommand(perform: close)
    }

    private var episodes: some View {
        VStack(spacing: 0) {
            Divider().overlay(Color.white.opacity(0.08))
            ForEach(Array(title.episodes.enumerated()), id: \.element.id) { i, e in
                EpisodeRow(item: e, focused: f == i)
                    .focusable().focusEffectDisabled().focused($f, equals: i)
                    .onTapGesture { lib.play(e) }
                    .contextMenu {
                        Button("Play") { lib.play(e) }
                        if e.inProgress { Button("Play from the Start") { lib.play(e, fromStart: true) } }
                        Button(e.watched ? "Mark as Unwatched" : "Mark as Watched") { lib.setWatched([e], !e.watched) }
                        Divider()
                        Button("Show in Finder") { lib.reveal(e) }
                    }
                    .onKeyPress(.return) { lib.play(e); return .handled }
                Divider().overlay(Color.white.opacity(0.08))
            }
        }
        .padding(.top, 6)
    }
}

struct EpisodeRow: View {
    let item: Item
    let focused: Bool
    @State private var hover = false
    var body: some View {
        HStack(spacing: 18) {
            Text("\(item.episode ?? 0)").font(.system(size: 22)).foregroundStyle(Color.dim).frame(width: 36)
            Artwork(item: item, preferFrame: true)
                .frame(width: 190, height: 107)
                .overlay(alignment: .bottom) { if item.inProgress { ProgressBar(value: item.progress) } }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.epLabel).font(.system(size: 15, weight: .semibold))
                    if item.watched { WatchedTick(size: 15) }
                }
                Text("\(formatDuration(item.probe.duration)) · \(item.res)\(item.probe.hdr.isEmpty ? "" : " · " + item.probe.hdr) · \(item.probe.bitDepth)-bit \(item.codecName)\(item.probe.audioLangs.count > 1 ? " · " + item.probe.audioLangs.joined(separator: "/") : "")")
                    .font(.system(size: 13)).foregroundStyle(Color.dim)
            }
            Spacer()
            Image(systemName: "play.circle.fill").font(.system(size: 28))
                .foregroundStyle(focused || hover ? Color.accent : Color.white.opacity(0.0))
        }
        .padding(.vertical, 12).padding(.horizontal, 10)
        .background(Color.white.opacity(focused || hover ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accent, lineWidth: focused ? 2 : 0))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
