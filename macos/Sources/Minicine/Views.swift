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
extension EnvironmentValues { @Entry var minicineStatic = false }

/// A ScrollView, or (when rendering offscreen) its content laid out plainly and clipped.
struct MaybeScroll<Content: View>: View {
    let axis: Axis.Set
    var staticHeight: CGFloat? = nil   // horizontal rows: their height, so the overflow can be clipped
    var onOffset: ((CGFloat) -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.minicineStatic) private var isStatic
    var body: some View {
        if isStatic, let h = staticHeight {
            Color.clear.frame(height: h).overlay(alignment: .topLeading) { content().fixedSize() }.clipped()
        } else if isStatic {
            Color.clear.overlay(alignment: .topLeading) { content().fixedSize(horizontal: false, vertical: true) }.clipped()
        } else {
            ScrollView(axis) { content() }.scrollIndicators(.hidden)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in onOffset?(y) }
        }
    }
}

struct NavRow: Identifiable {
    let index: Int            // position, for keyboard navigation
    let key: String           // stable identity, so rows below don't rebuild when one appears or disappears
    var id: String { key }
    let header: String?
    let titles: [Title]
    let strip: Bool
}

// MARK: - Root

struct ContentView: View {
    @Environment(Library.self) private var lib
    @Environment(\.openSettings) private var openSettings
    @State private var tab: Tab = .home
    @State private var query = ""
    @State private var detail: Title?
    @State private var lastFocus: Cell?
    @State private var size = CGSize(width: 1400, height: 900)
    @State private var trashing: Title?
    @State private var frames = FrameStore()
    @State private var flight: Flight?
    @State private var zoomCell: Cell?
    @State private var detailHeroVisible = true
    @State private var detailOpacity = 1.0
    @State private var scroll = ScrollOffset()   // per-frame; read only by ScrollLinked layers
    @State private var pastHero = false           // these two change only when a threshold is crossed
    @State private var heroAway = false
    @State private var heroIndex = 0
    @State private var hoverFocus = false
    @State private var demoPointer: CGPoint?
    @Namespace private var tabPill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: Cell?
    @FocusState private var searchFocused: Bool
    @Environment(\.minicineStatic) private var isStatic

    private var pad: CGFloat { max(28, size.width * 0.04) }
    private var gap: CGFloat { 12 }
    private var cardW: CGFloat { min(340, max(220, size.width * 0.19)) }
    private var cols: Int { max(1, Int((size.width - 2 * pad + gap) / (cardW + gap))) }
    private var gridCardW: CGFloat { (size.width - 2 * pad - CGFloat(cols - 1) * gap) / CGFloat(cols) }

    var body: some View {
        let built = buildRows()
        let heroH = min(size.height * 0.72, size.width * 0.52)
        let heroTitle = built.featured.isEmpty ? nil : built.featured[min(heroIndex, built.featured.count - 1)]
        let ambient = heroTitle.map { ImageStore.shared.ambient($0.item, $0.meta) } ?? Color.bg
        let pageTint = built.featured.isEmpty ? Color.bg : Color.bg.mix(with: ambient, by: 0.2)
        ZStack(alignment: .top) {
            // The page takes a wash of colour from the banner's artwork.
            // (In an overlay so its height can never change the page's layout.)
            Color.bg.overlay(alignment: .top) {
                VStack(spacing: 0) {
                    pageTint.frame(height: heroH)
                    LinearGradient(colors: [pageTint, Color.bg], startPoint: .top, endPoint: .bottom).frame(height: 520)
                }
                .modifier(ScrollLinked(scroll: scroll) { v, y in v.offset(y: -y) })
                .animation(Motion.gentle, value: heroTitle?.id)
            }
            .clipped()
            // Nothing to show yet (no folders, or nothing in them): a film's backdrop behind the empty screen.
            if lib.loaded && lib.titles.isEmpty && query.isEmpty {
                BackdropView().transition(.opacity)
            }
            ScrollViewReader { proxy in
                MaybeScroll(axis: .vertical, onOffset: { y in
                    scroll.y = y
                    let past = y > max(40, min(size.height * 0.72, size.width * 0.52) - 150), away = y > heroH * 0.6
                    if past != pastHero { pastHero = past }
                    if away != heroAway { heroAway = away }
                }) {
                    VStack(alignment: .leading, spacing: 0) {
                        Group {
                            if !lib.loaded && built.rows.isEmpty && query.isEmpty {
                                SkeletonHome(width: size.width, heroHeight: heroH, pad: pad, cardW: cardW, gap: gap)
                                    .transition(.opacity)
                            } else if !built.featured.isEmpty {
                                HeroView(titles: built.featured, index: $heroIndex, pad: pad, height: heroH, scroll: scroll, away: heroAway,
                                         pageTint: pageTint, paused: detail != nil || lib.player.isActive,
                                         play: { lib.play($0.item) }, info: { open($0, from: nil) })
                            } else {
                                Color.clear.frame(height: 84)
                            }
                        }
                        .id("top")
                        if built.rows.isEmpty && (lib.loaded || !query.isEmpty) { emptyState }
                        LazyVStack(alignment: .leading, spacing: 0) {   // lazy: only rows on screen are built
                            ForEach(built.rows) { row in rowView(row) }
                        }
                        .padding(.top, built.featured.isEmpty ? 0 : -60)
                    }
                    .padding(.bottom, 60)
                }
                .onChange(of: focus) { _, f in
                    // Hovering moves focus (so only one card is ever active) but must never scroll the page.
                    if hoverFocus { hoverFocus = false; return }
                    guard let f else { return }
                    withAnimation(Motion.spring) {
                        if f.r == 0 && !built.featured.isEmpty { proxy.scrollTo("top", anchor: .top) }
                        proxy.scrollTo(f, anchor: nil)
                    }
                }
                .onChange(of: tab) { _, _ in proxy.scrollTo("top", anchor: .top) }
            }
            topBar
            if let d = detail {
                DetailView(title: lib.titles.first { $0.id == d.id } ?? d, close: closeDetail, trash: { trashing = $0 },
                           heroVisible: detailHeroVisible, onHeroFrame: heroLanded)
                    .opacity(detailOpacity)
            }
            // The zoom: a copy of the artwork flying between the card and the detail banner, above everything.
            if let f = flight {
                let panel = Color.panel.mix(with: ImageStore.shared.ambient(f.title.item, f.title.meta), by: 0.09)
                Artwork(item: f.title.item, meta: f.title.meta, reveal: false)
                    .frame(width: f.size.width, height: f.size.height)
                    // Shading that morphs from the card's to the banner's, so neither end of the flight pops.
                    .overlay { Rectangle().fill(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .bottom, endPoint: .center)).opacity(1 - f.shade) }
                    .overlay {
                        ZStack {
                            LinearGradient(stops: [.init(color: panel, location: 0), .init(color: panel.opacity(0.6), location: 0.25),
                                                   .init(color: .clear, location: 0.6)], startPoint: .bottom, endPoint: .top)
                            LinearGradient(stops: [.init(color: panel.opacity(0.7), location: 0), .init(color: .clear, location: 0.55)],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                        .opacity(f.shade)
                    }
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: f.topRadius, bottomLeadingRadius: f.bottomRadius,
                                                      bottomTrailingRadius: f.bottomRadius, topTrailingRadius: f.topRadius))
                    .background {
                        UnevenRoundedRectangle(topLeadingRadius: f.topRadius, bottomLeadingRadius: f.bottomRadius,
                                               bottomTrailingRadius: f.bottomRadius, topTrailingRadius: f.topRadius)
                            .fill(.black).shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                    }
                    .scaleEffect(f.scale)
                    .opacity(f.opacity)
                    .position(f.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            }
            if !lib.onboarded && !isStatic { OnboardingView().transition(.opacity) }
            VStack(spacing: 12) {
                Spacer()
                ForEach(Devices.shared.jobs) { TransferBar(job: $0).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if let t = lib.toast { Toast(text: t, item: lib.toastItem).transition(.move(edge: .bottom).combined(with: .opacity)) }
                if lib.player.isActive && detail == nil { NowPlayingBar().transition(.move(edge: .bottom).combined(with: .opacity)) }
                if Casting.shared.active != nil { CastingBar().transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(.bottom, 24)
        }
        .coordinateSpace(.named("root"))
        .environment(\.demoPointer, demoPointer)
        .onReceive(NotificationCenter.default.publisher(for: Demo.note)) { n in runDemoStep(n.object as? Demo.Step, rows: built.rows) }
        .onReceive(NotificationCenter.default.publisher(for: AppCommand.note)) { n in
            switch n.object as? AppCommand {
            case .search(let q): if detail != nil { closeDetail() }; withAnimation(Motion.snappy) { tab = .home; query = q }
            case .open(let id): if let t = lib.titles.first(where: { $0.id == id }) { query = ""; open(t, from: nil) }
            case nil: break
            }
        }
        .animation(Motion.spring, value: lib.toast)
        .animation(Motion.spring, value: lib.onboarded)
        .animation(Motion.spring, value: Devices.shared.jobs.count)
        .modifier(TransferQuestion())
        .animation(Motion.spring, value: lib.player.isActive)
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            lib.refreshResume()
            if !isStatic { Casting.shared.search() }
        }
        .onChange(of: built.featured.map(\.id)) { old, new in
            // Keep the banner on the title it was showing if the list re-orders (e.g. after watching something).
            guard old.indices.contains(heroIndex), let i = new.firstIndex(of: old[heroIndex]) else {
                if heroIndex >= new.count { heroIndex = 0 }
                return
            }
            if i != heroIndex { withoutAnimation { heroIndex = i } }
        }
    }

    // MARK: Rows

    /// One strip per genre (from the metadata) with at least two titles, the biggest first. Highly rated titles lead.
    private func genreRows(_ list: [Title], max: Int) -> [(String, [Title], Bool)] {
        var byGenre: [String: [Title]] = [:]
        for t in list { for g in t.meta?.genres ?? [] { byGenre[g, default: []].append(t) } }
        return byGenre.filter { $0.value.count >= 2 && $0.value.count < list.count }
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
            .prefix(max)
            .map { g in (g.key, g.value.sorted { ($0.meta?.rating ?? 0) > ($1.meta?.rating ?? 0) }, true) }
    }

    private func buildRows() -> (featured: [Title], rows: [NavRow]) {
        let all = lib.titles
        var sections: [(String, [Title], Bool)] = []
        let resumeRow = "Continue watching"
        var hero: Title?
        var featured: [Title] = []
        if !query.isEmpty {
            let q = query.lowercased()
            let hits = all.filter {
                ([$0.title, $0.meta?.tmdbTitle ?? "", $0.type == .show ? "" : $0.item.url.lastPathComponent]
                 + ($0.meta?.genres ?? []) + ($0.meta?.cast ?? []) + ($0.meta?.director ?? []))
                    .joined(separator: " ").lowercased().contains(q)
            }
            sections = [("Results for “\(query)”", hits, false)]
        } else if tab != .home {
            let type: TitleType = tab == .movie ? .movie : tab == .show ? .show : .video
            let list = all.filter { $0.type == type }.sorted { $0.added > $1.added }
            // Rows by genre first (when there are enough titles for them to help), then everything.
            let genres = list.count >= 6 ? genreRows(list, max: 8) : []
            sections = genres + [(genres.isEmpty ? tab.rawValue : "All \(tab.rawValue.lowercased())", list, false)]
        } else {
            let cont = all.filter { $0.item.inProgress || ($0.type == .show && $0.played != nil && !$0.item.watched && $0.episodes.contains(where: \.watched)) }.sorted { ($0.played ?? .distantPast) > ($1.played ?? .distantPast) }
            let features = all.filter { $0.type != .video }
            let recent = features.sorted { $0.added > $1.added }
            hero = cont.first ?? recent.first ?? all.first
            // Banner: what you're watching, then recent titles that have real artwork (up to five).
            var seen = Set<String>()
            featured = ([hero].compactMap { $0 } + cont + recent.filter { $0.meta?.backdrop != nil })
                .filter { seen.insert($0.id).inserted }.prefix(5).map { $0 }
            let fancy = features.filter { $0.item.fancy }
            sections = [
                (resumeRow, cont, true),
                ("Recently added", Array(recent.prefix(20)), true),
                ("Shows", recent.filter { $0.type == .show }, true),
                ("Movies", recent.filter { $0.type == .movie }, true),
                ("4K & HDR", fancy.count >= 2 ? fancy : [], true),
            ] + genreRows(recent, max: 5) + [
                ("Other videos", all.filter { $0.type == .video }.sorted { $0.added > $1.added }, true),
            ]
        }
        var rows: [NavRow] = []
        for (name, list, strip) in sections where !list.isEmpty {
            if strip {
                rows.append(NavRow(index: rows.count, key: name, header: name, titles: list, strip: true))
            } else {
                for (i, start) in stride(from: 0, to: list.count, by: cols).enumerated() {
                    rows.append(NavRow(index: rows.count, key: "\(name)#\(i)", header: i == 0 ? name : nil,
                                       titles: Array(list[start..<min(start + cols, list.count)]), strip: false))
                }
            }
        }
        return (featured, rows)
    }

    @ViewBuilder private func rowView(_ row: NavRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let h = row.header {
                Text(h).font(.system(size: 19, weight: .semibold)).padding(.horizontal, pad)
                    .padding(.top, row.strip ? 0 : 8)
            }
            if row.strip {
                RowStrip(height: cardW * 9 / 16 + 50, pad: pad) {
                    LazyHStack(spacing: gap) {
                        ForEach(Array(row.titles.enumerated()), id: \.element.id) { c, t in
                            card(t, Cell(r: row.index, c: c), width: cardW)
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.vertical, 12)
                }
            } else {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(Array(row.titles.enumerated()), id: \.element.id) { c, t in
                        card(t, Cell(r: row.index, c: c), width: gridCardW)
                    }
                }
                .padding(.horizontal, pad)
                .padding(.vertical, 10)
            }
        }
        .padding(.bottom, row.strip ? 22 : 4)
    }

    private func card(_ t: Title, _ cell: Cell, width: CGFloat) -> some View {
        CardView(title: t, width: width, focused: focus == cell, hidden: zoomCell == cell && (detail != nil || flight != nil),
                 stagger: min(0.7, Double(cell.r) * 0.07 + Double(cell.c) * 0.04), staggerKey: "\(tab.rawValue)|\(t.id)",
                 play: { focus = cell; lib.play(t.item) }, details: { focus = cell; open(t, from: cell) },
                 hovered: { inside in
                     guard inside, detail == nil, !searchFocused, focus != cell else { return }
                     hoverFocus = true
                     focus = cell
                 })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("root")) } action: { frames.cards[cell] = $0 }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: cell)
            .onTapGesture { focus = cell; open(t, from: cell) }
            .onKeyPress(.return) { lib.play(t.item); return .handled }
            .onKeyPress(.space) { open(t, from: cell); return .handled }
            .onKeyPress("i") { open(t, from: cell); return .handled }
            .contextMenu { TitleMenu(title: t, info: { open(t, from: cell) }, trash: { trashing = t }) }
            .id(cell)
    }

    private var emptyState: some View {
        let folders = lib.roots.map { $0.path.replacingOccurrences(of: Paths.home.path, with: "~") }
        return Group {
            if !query.isEmpty {
                EmptyMessage(symbol: "magnifyingglass", title: "No results for “\(query)”",
                             message: "Check the spelling, or try a show, a film or an actor’s name.") {
                    Pill(label: "Clear Search", icon: "xmark") { query = "" }
                }
            } else if lib.roots.isEmpty {
                EmptyMessage(symbol: "film.stack", title: "Bring your films and shows",
                             message: "Choose the folders where your videos are. Minicine finds the films, shows and episodes, and adds posters and details.") {
                    Pill(label: "Choose Folders…", icon: "folder.badge.plus", primary: true) { lib.addFolders(FolderPanel.pick()) }
                }
            } else {
                EmptyMessage(symbol: "film.stack", title: "No videos yet",
                             message: "Nothing to play in \(ListFormatter.localizedString(byJoining: folders)) so far. Videos show up here as soon as they’re added.") {
                    Pill(label: "Add Folders…", icon: "folder.badge.plus", primary: true) { lib.addFolders(FolderPanel.pick()) }
                    Pill(label: "Change Folders…", icon: "gearshape") { openSettings() }
                }
            }
        }
        .padding(.top, max(40, size.height * 0.2))
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 26) {
            Text("MINICINE").font(.system(size: 20, weight: .heavy)).tracking(3.5).foregroundStyle(Color.accent)
            HStack(spacing: 4) {
                ForEach(Tab.allCases) { t in
                    let on = tab == t && query.isEmpty
                    Text(t.rawValue)
                        .font(.system(size: 14, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.white : Color.dim)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background {
                            if on {
                                let pill = Capsule().fill(Color.white.opacity(0.13)).overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
                                if isStatic { pill } else { pill.matchedGeometryEffect(id: "tab", in: tabPill) }
                            }
                        }
                        .contentShape(Capsule())
                        .onTapGesture { withAnimation(Motion.snappy) { query = ""; tab = t }; focus = Cell(r: 0, c: 0) }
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
                if query.isEmpty {
                    Text("/").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.dim)
                        .padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.dim.opacity(0.5)))
                        .opacity(searchFocused ? 0 : 1)
                } else {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14)).foregroundStyle(Color.dim)
                        .contentShape(Circle())
                        .modifier(Pressable { withAnimation(Motion.snappy) { query = "" }; searchFocused = true })
                        .help("Clear search")
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(width: 240)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(searchFocused ? Color.accent : Color.white.opacity(0.12)))
        }
        .padding(.leading, 86)
        .padding(.trailing, pad)
        .padding(.top, 14)
        .padding(.bottom, scrolledPastHero ? 12 : 26)
        .background {
            // Clear over the banner; frosted glass once the page scrolls underneath.
            ZStack {
                LinearGradient(colors: [Color.bg.opacity(0.7), Color.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .opacity(scrolledPastHero ? 0 : 1)
                Rectangle().fill(.clear).glass(in: Rectangle()).opacity(scrolledPastHero ? 1 : 0)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).opacity(scrolledPastHero ? 1 : 0) }
            }
            .animation(Motion.spring, value: scrolledPastHero)
        }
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

    /// Demo mode (MINICINE_DEMO=1): scripted steps, so motion can be recorded without touching the real mouse or keyboard.
    private func runDemoStep(_ step: Demo.Step?, rows: [NavRow]) {
        switch step {
        case .focus(let r, let c): withAnimation(Motion.snappy) { focus = Cell(r: r, c: c) }
        case .pointer(let p): withAnimation(.interactiveSpring(response: 0.3 * Motion.slow, dampingFraction: 0.8)) { demoPointer = p }
        case .open(let r, let c): if r < rows.count, c < rows[r].titles.count { open(rows[r].titles[c], from: Cell(r: r, c: c)) }
        case .close: closeDetail()
        case .tab(let t): withAnimation(Motion.snappy) { tab = t }
        case .hero(let i): withAnimation(Motion.gentle) { heroIndex = i }
        case .markWatched(let r, let c): if r < rows.count, c < rows[r].titles.count { let t = rows[r].titles[c]; lib.setWatched(t.type == .show ? t.episodes : [t.item], true) }
        case nil: break
        }
    }

    private var scrolledPastHero: Bool { pastHero || tab != .home || !query.isEmpty }

    /// Opens the detail panel. From a card, the card's artwork flies up into the panel's banner.
    private func open(_ t: Title, from cell: Cell?) {
        lastFocus = focus
        if let cell, let r = frames.cards[cell], !reduceMotion {
            zoomCell = cell
            detailHeroVisible = false
            flight = .onCard(t, r)
        } else {
            zoomCell = nil
            detailHeroVisible = true
        }
        withoutAnimation { detailOpacity = 0; detail = t }
        withAnimation(Motion.fade(0.22)) { detailOpacity = 1 }
    }

    /// The panel has laid out: fly the artwork to where its banner is, then hand over to the real banner.
    private func heroLanded(_ target: CGRect) {
        frames.detailHero = target
        guard let f = flight, !f.launched, let cell = zoomCell, let card = frames.cards[cell] else { return }
        Demo.log("open cell=\(cell) card=\(card) banner=\(target) size=\(size)")
        // Swap to banner size scaled down onto the card (no visible change), then scale up into place.
        withoutAnimation { flight = .shrunk(f.title, banner: target, card: card) }
        withAnimation(Motion.flight) {
            flight = .onBanner(f.title, target)
        } completion: {
            // Identical to the banner underneath now: reveal it and fade the copy away, so the logo and
            // buttons come through instead of popping in.
            detailHeroVisible = true
            withAnimation(Motion.fade(0.22)) { flight?.opacity = 0 } completion: { flight = nil }
        }
    }

    private func closeDetail() {
        Demo.log("close cell=\(String(describing: zoomCell)) card=\(zoomCell.flatMap { frames.cards[$0] }.map { "\($0)" } ?? "nil") banner=\(frames.detailHero.map { "\($0)" } ?? "nil") size=\(size)")
        let f = lastFocus ?? zoomCell
        if let cell = zoomCell, let d = detail, let from = frames.detailHero, let to = frames.cards[cell], !reduceMotion {
            // Start with a copy that looks exactly like the banner, fading the panel out around it.
            var start = Flight.onBanner(d, from)
            start.opacity = 0
            withoutAnimation { flight = start }
            // Cross-fade: the copy fades in while the real banner (artwork, logo, buttons) fades out.
            withAnimation(Motion.fade(0.12)) { flight?.opacity = 1; detailHeroVisible = false }
            withAnimation(Motion.fade(0.26)) { detailOpacity = 0 } completion: { detail = nil }
            withAnimation(Motion.flight) {
                flight = .shrunk(d, banner: from, card: to)
            } completion: {
                // Landed on the card: show the real card (title, badges) and fade the copy out over it.
                zoomCell = nil
                withAnimation(Motion.fade(0.16)) { flight?.opacity = 0 } completion: { flight = nil }
            }
        } else {
            withAnimation(Motion.fade(0.22)) { detailOpacity = 0 } completion: { detail = nil; zoomCell = nil }
        }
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
        .animation(Motion.snappy, value: hover)
        .onHover { hover = $0 }
        .modifier(Pressable(action: action))
    }
}

struct CardView: View {
    let title: Title
    let width: CGFloat
    let focused: Bool
    var hidden = false            // its artwork is flying to/from the detail panel
    var stagger: Double = 0
    var staggerKey: String? = nil
    let play: () -> Void
    let details: () -> Void
    var hovered: (Bool) -> Void = { _ in }
    @State private var hover = false
    @State private var pulse = 0

    var body: some View {
        let it = title.item
        let active = hover || focused
        VStack(alignment: .leading, spacing: 6) {
            Artwork(item: it, meta: title.meta)
                .frame(width: width, height: width * 9 / 16)
                .opacity(hidden ? 0 : 1)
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
                    if allWatched { WatchedTick().padding(8).transition(.scale(scale: 0.3).combined(with: .opacity)) }
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.55), value: allWatched)
                .overlay {
                    if hover || focused {
                        ZStack {
                            Color.black.opacity(0.35)
                            HStack(spacing: 8) {
                                CardAction(label: title.playLabel, icon: "play.fill", primary: true) { pulse += 1; play() }
                                CardAction(label: "Details", icon: "info.circle", primary: false, action: details)
                            }
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                        }
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottom) {
                    if it.inProgress { ProgressBar(value: it.progress) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accent, lineWidth: focused ? 2.5 : 0))
                .overlay(PlayPulse(trigger: pulse))
                .modifier(GlossyTilt(active: active && !hidden))
                .shadow(color: .black.opacity(active ? 0.65 : 0.25), radius: active ? 22 : 8, y: active ? 12 : 4)
                .opacity(hidden ? 0 : 1)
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
        .scaleEffect(active ? 1.05 : 1)
        .zIndex(active ? 1 : 0)
        .animation(Motion.snappy, value: active)
        .contentShape(Rectangle())
        .onHover { hover = $0; hovered($0) }
        .modifier(StaggerIn(delay: stagger, key: staggerKey))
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
                    .shadow(color: Color.accent.opacity(0.6), radius: 3)
            }
        }
        .frame(height: 3)
        .animation(Motion.spring, value: value)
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
    var genres = true
    var body: some View {
        HStack(spacing: 10) {
            if let y = title.displayYear { Text(String(y)) }
            if let r = title.meta?.rating, r > 0 {
                if full, let url = title.meta?.imdbURL {
                    // In the details: the rating opens the title on IMDb.
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Text("IMDb").font(.system(size: 10, weight: .heavy)).foregroundStyle(.black)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: RoundedRectangle(cornerRadius: 3))
                            Text(String(format: "%.1f", r)).foregroundStyle(.white.opacity(0.9))
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help("Open on IMDb")
                } else {
                    Text("★ \(String(format: "%.1f", r))")
                }
            }
            if title.type == .show { Text("\(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")") }
            else { Text(formatDuration(title.item.probe.duration)) }
            Badges(item: title.item)
            if full, genres, let g = title.meta?.genres, !g.isEmpty { Text(g.prefix(3).joined(separator: ", ")) }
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
        .animation(Motion.snappy, value: hover)
        .onHover { hover = $0 }
        .modifier(Pressable(action: action))
    }
}

// MARK: - Detail

struct DetailView: View {
    let title: Title
    let close: () -> Void
    let trash: (Title) -> Void
    var renderWidth: CGFloat? = nil   // offscreen rendering: just the content, no overlay
    var heroVisible = true             // false while the zoom transition's copy is flying in
    var onHeroFrame: (CGRect) -> Void = { _ in }
    @Environment(Library.self) private var lib
    @FocusState private var f: Int?   // -1 = primary button, 0... = episodes
    @State private var contentHeight: CGFloat = 700
    @State private var appeared = false
    @State private var trailerOn = false
    @State private var trailerShown = false
    @State private var chosenVideo: String?     // a recap or season trailer picked from the list
    @State private var scrollToTop = 0
    // Automatic trailer: muted, behind the logo and buttons, after the artwork has had a moment.
    @State private var autoTrailer: String?
    @State private var autoShown = false
    @State private var autoMuted = true
    @AppStorage(TrailerSettings.bannerKey) private var autoTrailers = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The panel takes a little of the backdrop's colour.
    private var ambient: Color { ImageStore.shared.ambient(title.item, title.meta) }
    private var panelColor: Color { Color.panel.mix(with: ambient, by: 0.09) }
    private var shown: Bool { appeared || renderWidth != nil }

    var body: some View {
        if let w = renderWidth { content(width: w).frame(width: w).background(panelColor) } else { overlay }
    }

    private var overlay: some View {
        GeometryReader { geo in
            let w = min(1020, geo.size.width - 60)
            // Anchored to the top (not centred), so the banner never moves when the content's height is measured.
            ZStack(alignment: .top) {
                Color.black.opacity(0.75).onTapGesture(perform: close)
                // Soft glow of the artwork's colour behind the panel (a gradient: cheap to redraw while fading).
                RadialGradient(colors: [ambient.opacity(0.4), ambient.opacity(0.12), .clear], center: .center,
                               startRadius: 0, endRadius: max(w, geo.size.height) * 0.62)
                    .frame(width: w * 1.6, height: geo.size.height * 1.2)
                    .offset(y: -geo.size.height * 0.1)
                    .allowsHitTesting(false)
                ScrollViewReader { proxy in
                    ScrollView {
                        content(width: w)
                            .id("detail-top")
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    }
                    .onChange(of: scrollToTop) { _, _ in withAnimation(Motion.spring) { proxy.scrollTo("detail-top", anchor: .top) } }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: w, height: min(contentHeight, geo.size.height - 56))
                .background(panelColor)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.08)))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .frame(width: 34, height: 34).background(Color.black.opacity(0.65), in: Circle())
                        .contentShape(Circle()).onTapGesture(perform: close).padding(14)
                        .help("Close (Esc)")
                }
                .background(RoundedRectangle(cornerRadius: 16).fill(.black).shadow(color: .black.opacity(0.75), radius: 40, y: 18))
                // A glow in the artwork's colour spilling out around the dialog, like light off the screen.
                .background {
                    RoundedRectangle(cornerRadius: 40)
                        .fill(ambient.mix(with: .white, by: 0.08))
                        .padding(-18)
                        .blur(radius: 70)
                        .opacity(appeared ? 0.55 : 0)
                        .animation(Motion.gentle, value: ambient)
                        .allowsHitTesting(false)
                }
                .padding(.top, 36)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { withAnimation(Motion.spring.delay(0.12 * Motion.slow)) { appeared = true } }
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
            hero(it, height: width * 9 / 16)
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 14) {
                        MetaLine(title: title, full: true, genres: false)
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
                if title.type == .show && renderWidth == nil {
                    RecapsSection(show: title.displayTitle, season: it.season ?? 1) { v in
                        chosenVideo = v.id
                        trailerShown = false
                        trailerOn = true
                        scrollToTop += 1
                    }
                }
                if title.type == .show { episodes }
            }
            .padding(.horizontal, 40)
            .padding(.top, 4)
            .padding(.bottom, 40)
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 24)
        }
    }

    private func trailer(_ id: String) -> some View {
        TrailerPlayer(videoID: id, muted: autoMuted, controls: false, cover: false, fillWidth: true) { state in
            if state == "playing" {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.4))
                    withAnimation(.easeInOut(duration: 1.4)) { autoShown = true }
                }
            }
            if state == "ended" || state.hasPrefix("error") {
                withAnimation(.easeInOut(duration: 0.8)) { autoShown = false }
            }
        }
    }

    // Artwork, logo, and the two things you came here to do.
    private func hero(_ it: Item, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(item: it, meta: title.meta).frame(height: height).frame(maxWidth: .infinity).clipped()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("root")) } action: { onHeroFrame($0) }
            if let id = autoTrailer, !trailerOn {
                // On a black stage, filling the width (see TrailerPlayer.fillWidth): trailers come in every shape, often a
                // wide film letterboxed inside 16:9, and whatever bars are left disappear into the stage, whose top fades
                // into the panel.
                ZStack {
                    panelColor
                    ZStack {
                        Color.black
                        trailer(id)
                    }
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12)], startPoint: .top, endPoint: .bottom))
                }
                .frame(height: height).frame(maxWidth: .infinity).clipped()
                .opacity(autoShown ? 1 : 0)
                .allowsHitTesting(false)
            }
            LinearGradient(stops: [.init(color: panelColor, location: 0), .init(color: panelColor.opacity(0.6), location: 0.25),
                                   .init(color: .clear, location: 0.6)], startPoint: .bottom, endPoint: .top)
                .opacity(shown ? 1 : 0)
            LinearGradient(stops: [.init(color: panelColor.opacity(0.7), location: 0), .init(color: .clear, location: 0.55)],
                           startPoint: .leading, endPoint: .trailing)
                .opacity(shown ? 1 : 0)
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
                    if title.meta?.trailers?.first != nil {
                        Pill(label: "Trailer", icon: "play.rectangle") { chosenVideo = nil; trailerShown = false; trailerOn = true }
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
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
        }
        .overlay(alignment: .bottomTrailing) {
            if autoShown && !trailerOn {
                Image(systemName: autoMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .glass(in: Circle())
                    .contentShape(Circle())
                    .modifier(Pressable { autoMuted.toggle() })
                    .help(autoMuted ? "Unmute trailer" : "Mute trailer")
                    .padding(22)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(.easeInOut(duration: 0.6), value: autoShown)
        .task(id: it.id) {
            // Like Netflix: the artwork first, then the trailer, muted.
            guard autoTrailers, !reduceMotion, renderWidth == nil, !lib.player.isActive,
                  let id = title.meta?.trailers?.first else { return }
            try? await Task.sleep(for: .seconds(TrailerSettings.bannerDelay))
            if Task.isCancelled || lib.player.isActive || trailerOn { return }
            autoMuted = true
            autoTrailer = id
        }
        .onChange(of: trailerOn) { _, on in if on { autoTrailer = nil; autoShown = false } }
        .frame(height: height)
        // The trailer, with sound and YouTube's controls, plays over the whole banner until it ends or is closed.
        .overlay {
            if trailerOn, let id = chosenVideo ?? title.meta?.trailers?.first {
                ZStack(alignment: .topLeading) {
                    Color.black
                    TrailerPlayer(videoID: id, muted: false, controls: true, cover: false) { state in
                        if state == "playing" { withAnimation(.easeOut(duration: 0.5)) { trailerShown = true } }
                        if state == "ended" || state.hasPrefix("error") { withAnimation(Motion.fade(0.4)) { trailerOn = false } }
                    }
                    .id(id)   // a different video reloads the player
                    .opacity(trailerShown ? 1 : 0)
                    Label("Close", systemImage: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .glass(in: Capsule())
                        .contentShape(Capsule())
                        .modifier(Pressable { withAnimation(Motion.fade(0.3)) { trailerOn = false } })
                        .padding(16)
                }
                .transition(.opacity)
            }
        }
        .animation(Motion.fade(0.3), value: trailerOn)
        // Hidden (all of it: artwork, logo, buttons) while the zoom's copy stands in for it.
        .opacity(heroVisible ? 1 : 0)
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
            if let c = title.meta?.cast, !c.isEmpty { PeopleFact(label: "Cast", names: Array(c.prefix(3))) }
            if let d = title.meta?.director, !d.isEmpty { PeopleFact(label: "Director", names: Array(d.prefix(2))) }
            if let w = title.meta?.writer, !w.isEmpty { PeopleFact(label: w.count == 1 ? "Writer" : "Writers", names: Array(w.prefix(2))) }
            if let g = title.meta?.genres, !g.isEmpty { Fact(label: "Genres", value: g.prefix(3).joined(separator: ", ")) }
            if title.type == .show, let st = title.meta?.status {
                let first = title.meta?.year.map(String.init)
                Fact(label: "Status", value: st == "Continuing" ? "Still airing" + (first.map { " · since \($0)" } ?? "") : st)
            } else if let d = formatAirDate(title.meta?.released) {
                Fact(label: "Released", value: d)
            }
            if let c = title.meta?.country { Fact(label: "Country", value: c) }
            if let a = title.meta?.awards { Fact(label: "Awards", value: a) }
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
            : "\(seasons.first == 0 ? "Specials" : "Season \(seasons.first ?? 1)") · \(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Episodes").font(.system(size: 20, weight: .semibold))
                Text(summary).font(.system(size: 13)).foregroundStyle(Color.dim)
            }
            VStack(spacing: 6) {
                ForEach(Array(title.episodes.enumerated()), id: \.element.id) { i, e in
                    EpisodeRow(item: e, meta: title.meta?.episode(e.season, e.episode), focused: f == i)
                        .modifier(StaggerIn(delay: 0.18 + min(0.5, Double(i) * 0.04)))
                        .focusable().focusEffectDisabled().focused($f, equals: i)
                        .onTapGesture { lib.play(e) }
                        .onKeyPress(.return) { lib.play(e); return .handled }
                        .contextMenu {
                            Button("Play") { lib.play(e) }
                            if e.inProgress { Button("Play from the Start") { lib.play(e, fromStart: true) } }
                            Button(e.watched ? "Mark as Unwatched" : "Mark as Watched") { lib.setWatched([e], !e.watched) }
                            PlayOnTVMenu(item: e)
                            SendToDeviceMenu(items: [e], title: "\(title.displayTitle) \(e.epLabel)")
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
                    CastButton(item: item).opacity(hover || focused ? 1 : 0.35)
                }
                let aired = formatAirDate(meta?.aired)
                if aired != nil || meta?.rating != nil {
                    HStack(spacing: 10) {
                        if let aired { Text(aired) }
                        if let r = meta?.rating, r > 0 { Text("★ \(String(format: "%.1f", r))") }
                    }
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.dim)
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
