import ImageIO
import SwiftUI

// MARK: - Pictures

@MainActor @Observable
final class ImageStore {
    static let shared = ImageStore()
    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    func load(_ url: URL, maxPixel: Int, logo: Bool = false) async {
        let key = url.path
        if images[key] != nil || loading.contains(key) { return }
        loading.insert(key)
        defer { loading.remove(key) }
        let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
            // A logo drawn in black (made for a white page) would vanish on Minicine's dark one: it's shown in white instead.
            if logo && ImageStore.isDark(cg) { return UIImage(cgImage: cg).withRenderingMode(.alwaysTemplate) }
            return UIImage(cgImage: cg)
        }.value
        if let img { images[key] = img }
    }

    /// Whether the visible part of a picture is nearly black.
    nonisolated private static func isDark(_ cg: CGImage) -> Bool {
        let w = 64, h = 32
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = { ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)); return ctx.data }() else { return false }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var solid = 0, bright = 0
        for i in 0..<(w * h) {
            let a = Double(p[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            solid += 1
            // Any real colour or light in it (a glowing rim, a red letter) means it was drawn to be seen as it is.
            if (0.2126 * Double(p[i * 4]) + 0.7152 * Double(p[i * 4 + 1]) + 0.0722 * Double(p[i * 4 + 2])) / 255 / a > 0.3 { bright += 1 }
        }
        return solid > 20 && Double(bright) / Double(solid) < 0.02
    }
}

/// A picture from a file on the phone, or a plain tile with the title when there's none.
struct FileImage: View {
    let url: URL?
    var maxPixel = 900
    var label = ""
    var fit = false
    var centred = false
    var body: some View {
        let img = url.flatMap { ImageStore.shared.images[$0.path] }
        (fit ? Color.clear : Color.panel)
            .overlay(alignment: fit && !centred ? .bottomLeading : .center) {
                if let img { Image(uiImage: img).resizable().aspectRatio(contentMode: fit ? .fit : .fill).transition(.opacity) }
                else if !label.isEmpty {
                    Text(label).font(.footnote.weight(.semibold)).foregroundStyle(Color.dim).multilineTextAlignment(.center).padding(8)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.25), value: img != nil)
            .foregroundStyle(.white)
            .task(id: url) { if let url { await ImageStore.shared.load(url, maxPixel: maxPixel, logo: fit) } }
    }
}

extension Library {
    private func existing(_ url: URL?) -> URL? { _ = artVersion; return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }
    /// The wide picture for a title: its backdrop, else a frame from the video (sent along by the Mac).
    func wideArt(_ item: Item, _ meta: Meta?) -> URL? { existing(meta?.backdropURL) ?? existing(thumbFile(forVideoAt: item.url)) }
    func logo(_ meta: Meta?) -> URL? { existing(meta?.logoURL) }
    func poster(_ meta: Meta?) -> URL? { existing(meta?.poster.map { Paths.art.appending(path: $0) }) }
    func episodeArt(_ item: Item, _ meta: Meta?) -> URL? {
        existing(meta?.episode(item.season, item.episode)?.still.flatMap(URL.init(string:)).map(Stills.file(for:)))
            ?? existing(thumbFile(forVideoAt: item.url)) ?? existing(meta?.backdropURL)
    }
}

// MARK: - Library

/// Where the app is: which tab, and which title pages are open (so links, tests and the banner can all steer it).
@MainActor @Observable
final class Nav {
    static let shared = Nav()
    var tab = 0
    var path: [Route] = []
    var nudge: CGFloat?        // screenshots only: see ShelfNudge
}

/// A title's page, and the card it grew out of (so it can shrink back into the same one).
struct Route: Hashable {
    let id: String
    var source = ""
    var key: String { source + "|" + id }
    static let search = Route(id: "?search")
}

struct HomeView: View {
    let showDevices: () -> Void
    @Environment(Library.self) private var lib
    @Namespace private var zoom
    @State private var deleting: Title?

    var body: some View {
        @Bindable var nav = Nav.shared
        NavigationStack(path: $nav.path) {
            Group {
                if !lib.loaded { HomeSkeleton() }
                else if lib.titles.isEmpty { ScrollView { empty } }
                else { wall }
            }
            .background(Color.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Search", systemImage: "magnifyingglass") { nav.path.append(.search) }.tint(.white)
                }
            }
            .overlay(alignment: .topLeading) {
                // The wordmark sits on the banner itself (a toolbar item would put it in a glass bubble).
                Text("MINICINE").font(.system(size: 19, weight: .black)).kerning(3.5).foregroundStyle(Color.accent).shadow(color: .black.opacity(0.6), radius: 6)
                    .padding(.leading, 20).offset(y: -34).allowsHitTesting(false).opacity(nav.path.isEmpty ? 1 : 0)
            }
            .navigationDestination(for: Route.self) { r in
                if r == .search { SearchView(zoom: zoom, menu: { AnyView(menu($0)) }) }
                else if let t = lib.titles.first(where: { $0.id == r.id }) {
                    DetailView(title: t).navigationTransition(.zoom(sourceID: r.key, in: zoom))
                } else { GoneView() }
            }
            .confirmationDialog("Delete “\(deleting?.displayTitle ?? "")” from this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { t in
                Button("Delete", role: .destructive) { lib.delete(t.files) }
            } message: { t in Text("\(Bytes.text(t.files.filter { $0.away == nil }.map(\.size).reduce(0, +))). There’s no Trash on a phone: it’s gone for good.") }
        }
    }

    // What's on, in the order you'd reach for it: the banner, what you were watching, then the shelves.
    private var going: [Title] {
        lib.titles.filter { $0.item.inProgress || ($0.type == .show && $0.played != nil && !$0.episodes.allSatisfy(\.watched)) }
            .sorted { ($0.played ?? .distantPast) > ($1.played ?? .distantPast) }
    }

    private var featured: [Title] {
        let withArt = lib.titles.filter { $0.type != .video && lib.wideArt($0.item, $0.meta) != nil }
        let rest = withArt.filter { t in !going.contains { $0.id == t.id } }.sorted { $0.added > $1.added }
        return Array((going.filter { t in withArt.contains { $0.id == t.id } }.prefix(2) + rest).prefix(5))
    }

    /// Genres worth a shelf of their own: the ones several titles share.
    private var genres: [(String, [Title])] {
        var by: [String: [Title]] = [:]
        for t in lib.titles where t.type != .video { for g in t.meta?.genres?.prefix(3) ?? [] { by[g, default: []].append(t) } }
        let need = lib.titles.count >= 14 ? 4 : 3
        return by.filter { $0.value.count >= need }.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(4)
            .map { ($0.key, $0.value.sorted { $0.added > $1.added }) }
    }

    private var wall: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !featured.isEmpty { Hero(titles: featured, zoom: zoom) }
                let going = going
                if !going.isEmpty {
                    shelf("Continue Watching", 0) { ForEach(going) { card($0, "going", wide: true) } }
                }
                let shelves: [(String, [Title])] = [("Shows", TitleType.show), ("Films", .movie)].map { name, type in
                    (name, lib.titles.filter { $0.type == type }.sorted { $0.added > $1.added })
                } + genres + [("Other videos", lib.titles.filter { $0.type == .video }.sorted { $0.added > $1.added })]
                ForEach(Array(shelves.enumerated()), id: \.element.0) { i, s in
                    if !s.1.isEmpty { shelf(s.0, i + 1) { ForEach(s.1) { card($0, s.0, wide: $0.type == .video) } } }
                }
            }
            .padding(.bottom, 24)
            .padding(.top, featured.isEmpty ? 60 : 0)
        }
        .ignoresSafeArea(edges: featured.isEmpty ? [] : .top)
        .refreshable { await lib.scan(); await Remote.shared.refreshAll() }
    }

    private func shelf<C: View>(_ name: String, _ index: Int, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.title3.weight(.semibold)).padding(.horizontal, 16)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) { content() }.padding(.horizontal, 16).scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .modifier(ShelfNudge(x: Nav.shared.nudge))
        }
        .reveal("shelf-" + name, index)
    }

    private func card(_ t: Title, _ shelf: String, wide: Bool) -> some View {
        let r = Route(id: t.id, source: shelf)
        return NavigationLink(value: r) {
            Group { if wide { WideCard(title: t) } else { PosterCard(title: t).frame(width: 118) } }
                .matchedTransitionSource(id: r.key, in: zoom)
        }
        .buttonStyle(PressStyle())
        .contextMenu { menu(t) }
    }

    @ViewBuilder private func menu(_ t: Title) -> some View {
        Button(t.playLabel, systemImage: "play.fill") { lib.play(t.item) }
        let list = t.files, here = list.filter { $0.away == nil }
        let all = list.allSatisfy(\.watched)
        Button(all ? "Mark as Unwatched" : "Mark as Watched", systemImage: all ? "circle" : "checkmark.circle") { lib.setWatched(list, !all) }
        if here.count < list.count { Button("Keep on This \(Keep.device)…", systemImage: "arrow.down.circle") { Remote.shared.keep(list, title: t.displayTitle) } }
        if !here.isEmpty {
            SendButtons(items: here, title: t.displayTitle)
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = t }
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 46)).foregroundStyle(Color.accent)
            Text("Nothing to watch yet").font(.title2.weight(.semibold))
            Text(Devices.shared.peers.isEmpty
                 ? "Pair this phone with Minicine on your computer, then send films and shows across. They play here with no internet."
                 : "On your computer, right-click a film or show in Minicine and choose Send. Or open Devices here and bring one over.")
                .multilineTextAlignment(.center).foregroundStyle(Color.dim)
            Button(Devices.shared.peers.isEmpty ? "Pair with a Computer" : "Open Devices", action: showDevices).buttonStyle(.borderedProminent).foregroundStyle(.black)
            Text("You can also copy videos into Minicine’s folder with the Files app.").font(.footnote).foregroundStyle(Color.dim).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32).padding(.top, 90)
        .reveal("empty")
    }
}

/// The banner: a few titles to swipe through, each with its backdrop, logo and a Play button.
struct Hero: View {
    let titles: [Title]
    let zoom: Namespace.ID
    @Environment(Library.self) private var lib
    @State private var at: String?

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(titles) { t in page(t).containerRelativeFrame(.horizontal).id(t.id) }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $at)
        .frame(height: 540)
        .overlay(alignment: .bottom) {
            if titles.count > 1 {
                HStack(spacing: 6) {
                    ForEach(titles) { t in
                        Capsule().fill(.white.opacity((at ?? titles[0].id) == t.id ? 0.95 : 0.3)).frame(width: (at ?? titles[0].id) == t.id ? 16 : 6, height: 6)
                    }
                }
                .animation(.spring(duration: 0.35), value: at)
                .padding(.bottom, 2)
            }
        }
    }

    private func page(_ t: Title) -> some View {
        let it = t.item, art = lib.wideArt(it, t.meta), r = Route(id: t.id, source: "hero")
        return ZStack(alignment: .bottom) {
            // The picture stretches when you pull down, instead of leaving a gap above it.
            FileImage(url: art, maxPixel: 1600, label: "")
                .visualEffect { c, g in
                    let y = max(0, g.frame(in: .scrollView(axis: .vertical)).minY)
                    return c.scaleEffect(1 + y / 540, anchor: .bottom)
                }
            LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.22), .init(color: .clear, location: 0.45),
                                   .init(color: Color.bg.opacity(0.85), location: 0.82), .init(color: Color.bg, location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 12) {
                if let logo = lib.logo(t.meta) {
                    FileImage(url: logo, maxPixel: 800, fit: true, centred: true).frame(width: 250, height: 92).shadow(color: .black.opacity(0.6), radius: 12, y: 4)
                } else {
                    Text(t.displayTitle).font(.system(size: 32, weight: .bold)).multilineTextAlignment(.center).shadow(color: .black.opacity(0.7), radius: 10)
                }
                Text(([t.displayYear.map(String.init), t.meta?.rating.map { "★ " + String(format: "%.1f", $0) }] + (t.meta?.genres?.prefix(2).map { Optional($0) } ?? []))
                    .compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                HStack(spacing: 10) {
                    Button { Haptic.play(); lib.play(it) } label: {
                        Label(t.playLabel, systemImage: "play.fill").font(.headline).padding(.horizontal, 22).frame(height: 46)
                            .background(.white, in: Capsule()).foregroundStyle(.black)
                    }
                    NavigationLink(value: r) {
                        Label("Details", systemImage: "info.circle").font(.headline).padding(.horizontal, 18).frame(height: 46)
                            .glass(in: Capsule()).foregroundStyle(.white)
                    }
                }
                .buttonStyle(PressStyle())
                if it.inProgress {
                    VStack(spacing: 5) {
                        Progress(value: it.progress).clipShape(Capsule()).frame(width: 190)
                        Text("\(formatDuration(max(60, it.probe.duration - it.resume))) left").font(.caption2).foregroundStyle(Color.dim)
                    }
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 26)
            .reveal("hero-" + t.id)
        }
        .frame(height: 540)
        .clipped()
        .matchedTransitionSource(id: r.key, in: zoom)
    }
}

/// Placeholders in the shape of the library, while it's read for the first time.
struct HomeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Rectangle().fill(Color.panel).frame(height: 420)
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 5).fill(Color.panel).frame(width: 120, height: 20)
                    HStack(spacing: 12) { ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 10).fill(Color.panel).frame(width: 118, height: 177) } }
                }
                .padding(.leading, 16)
            }
            Spacer(minLength: 0)
        }
        .shimmer()
        .ignoresSafeArea(edges: .top)
        .accessibilityLabel("Loading your library")
    }
}

/// Everything, filtered as you type.
struct SearchView: View {
    let zoom: Namespace.ID
    let menu: (Title) -> AnyView
    @Environment(Library.self) private var lib
    @State private var query = ""
    @State private var focused = true

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = (q.isEmpty ? lib.titles : lib.titles.filter { $0.displayTitle.lowercased().contains(q) || $0.title.lowercased().contains(q) })
            .sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], alignment: .leading, spacing: 16) {
                ForEach(shown) { t in
                    let r = Route(id: t.id, source: "search")
                    NavigationLink(value: r) { PosterCard(title: t).matchedTransitionSource(id: r.key, in: zoom) }
                        .buttonStyle(PressStyle()).contextMenu { menu(t) }
                }
            }
            .padding(16)
            .animation(.spring(duration: 0.35), value: shown.map(\.id))
            if shown.isEmpty { ContentUnavailableView.search(text: query).padding(.top, 60) }
        }
        .background(Color.bg)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, isPresented: $focused, placement: .navigationBarDrawer(displayMode: .always), prompt: "Films and shows")
    }
}

struct GoneView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Color.bg.ignoresSafeArea().onAppear { dismiss() } }
}

/// "Send to <device>…" for each paired device.
struct SendButtons: View {
    let items: [Item]
    let title: String
    private var devices: Devices { .shared }
    var body: some View {
        ForEach(devices.peers) { p in
            Button(devices.isNearby(p) ? "Send to \(p.name)…" : "Send to \(p.name) (not nearby)", systemImage: p.symbol) {
                devices.ask(sending: items, title: title, to: p)
            }
            .disabled(!devices.isNearby(p))
        }
    }
}

struct PosterCard: View {
    let title: Title
    @Environment(Library.self) private var lib
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FileImage(url: lib.poster(title.meta) ?? lib.wideArt(title.item, title.meta), maxPixel: 500, label: title.displayTitle)
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay(alignment: .bottom) { if title.item.inProgress { Progress(value: title.item.progress) } }
                .overlay(alignment: .topTrailing) { if title.files.allSatisfy(\.watched) { WatchedMark() } }
                .overlay(alignment: .topLeading) { if title.away { AwayMark() } }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 5)
            Text(title.displayTitle).font(.footnote.weight(.medium)).lineLimit(1)
            Text(title.type == .show ? "\(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")" : title.displayYear.map(String.init) ?? " ")
                .font(.caption2).foregroundStyle(Color.dim)
        }
        .shelfEdge()
    }
}

struct WideCard: View {
    let title: Title
    var flexible = false
    @Environment(Library.self) private var lib
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FileImage(url: lib.wideArt(title.item, title.meta), maxPixel: 800, label: title.displayTitle)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { if title.item.inProgress { Image(systemName: "play.circle.fill").font(.system(size: 38)).foregroundStyle(.white, .black.opacity(0.45)) } }
                .overlay(alignment: .bottom) { if title.item.inProgress { Progress(value: title.item.progress) } }
                .overlay(alignment: .topLeading) { if title.item.away != nil { AwayMark() } }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 5)
            Text(title.displayTitle).font(.footnote.weight(.medium)).lineLimit(1)
            Text(title.type == .show ? title.item.epLabel + (title.item.inProgress ? " · \(formatDuration(max(60, title.item.probe.duration - title.item.resume))) left" : "") : formatDuration(max(60, title.item.probe.duration - title.item.resume)) + (title.item.inProgress ? " left" : ""))
                .font(.caption2).foregroundStyle(Color.dim)
        }
        .shelfEdge()
        .frame(width: flexible ? nil : 230)
    }
}

struct Progress: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Color.white.opacity(0.25)
                Color.accent.frame(width: g.size.width * value)
            }
        }
        .frame(height: 3)
    }
}

/// On a card: this one is on your computer, and plays from there.
struct AwayMark: View {
    var body: some View {
        Image(systemName: "laptopcomputer").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
            .padding(5).background(.black.opacity(0.55), in: Circle()).padding(5)
            .accessibilityLabel("On your computer")
    }
}

enum Keep {
    @MainActor static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
}

struct WatchedMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill").font(.callout).foregroundStyle(.white, .black.opacity(0.55)).padding(5)
    }
}

/// What will play: the audio and subtitles Minicine picked (or you did), changeable here or in the player.
struct TrackSummary: View {
    let item: Item
    @Environment(Library.self) private var lib
    var body: some View {
        let c = lib.trackChoice(item), r = c.resolved(for: item)
        if !item.audioTracks.isEmpty && (item.audioTracks.count > 1 || !item.subTracks.isEmpty) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    TrackMenu(item: item, audio: true, current: r.audio, off: false) { t in lib.setTrackRule(item, audio: t, sub: r.sub, subOff: r.sub == nil) }
                    if !item.subTracks.isEmpty {
                        TrackMenu(item: item, audio: false, current: r.sub, off: r.sub == nil) { t in lib.setTrackRule(item, audio: r.audio, sub: t, subOff: t == nil) }
                    }
                }
                if !c.note.isEmpty { Text(c.note).font(.caption).foregroundStyle(Color.dim) }
            }
        }
    }
}

struct TrackMenu: View {
    let item: Item
    let audio: Bool
    let current: Track?
    let off: Bool
    let pick: (Track?) -> Void
    var body: some View {
        Menu {
            if !audio { Button { pick(nil) } label: { if off { Label("Off", systemImage: "checkmark") } else { Text("Off") } } }
            ForEach(audio ? item.audioTracks : item.subTracks) { t in
                Button { pick(t) } label: { if t.n == current?.n { Label(t.label, systemImage: "checkmark") } else { Text(t.label) } }
            }
        } label: {
            Label(current?.language ?? (audio ? "Audio" : "Subtitles off"), systemImage: audio ? "speaker.wave.2" : "captions.bubble")
                .font(.footnote.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.white.opacity(0.1), in: Capsule())
        }
        .foregroundStyle(.white)
    }
}


/// A shelf settles on a card's edge. For screenshots (the test driver's `show` with `nudge`) it is instead held
/// part-way through a scroll.
struct ShelfNudge: ViewModifier {
    let x: CGFloat?
    func body(content: Content) -> some View {
        if let x { content.scrollPosition(.constant(ScrollPosition(x: x))) } else { content.scrollTargetBehavior(.viewAligned) }
    }
}
