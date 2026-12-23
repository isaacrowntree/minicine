import SwiftUI

/// A title's page: its backdrop and logo, tinted by the artwork, then Play, what it's about, and its episodes.
struct DetailView: View {
    let title: Title
    @Environment(Library.self) private var lib
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var expanded = false
    @State private var season: Int?

    private var list: [Item] { title.files }
    private var here: [Item] { list.filter { $0.away == nil } }
    private var seasons: [Int] { Array(Set(title.episodes.map { $0.season ?? 1 })).sorted { Library.seasonOrder($0) < Library.seasonOrder($1) } }
    private func seasonName(_ s: Int) -> String { s == 0 ? "Specials" : "Season \(s)" }

    var body: some View {
        let it = title.item, art = lib.wideArt(it, title.meta)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(art)
                VStack(alignment: .leading, spacing: 18) {
                    facts(it).reveal("d-facts-" + title.id, 0)
                    play(it).reveal("d-play-" + title.id, 1)
                    about.reveal("d-about-" + title.id, 2)
                    TrackSummary(item: it).reveal("d-tracks-" + title.id, 3)
                    if title.type == .show { episodes.reveal("d-eps-" + title.id, 4) }
                    Text(title.type == .show ? "\(title.episodes.count) files · \(Bytes.text(title.episodes.map(\.size).reduce(0, +)))" : it.techLine)
                        .font(.caption2).foregroundStyle(Color.dim)
                    if let name = list.lazy.compactMap({ Remote.shared.name(of: $0) }).first {
                        Label(here.isEmpty ? "On \(name). Plays from there over Wi-Fi, without copying." : "Some of this is on \(name), and plays from there over Wi-Fi.", systemImage: "laptopcomputer")
                            .font(.caption2).foregroundStyle(Color.dim)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 40)
        }
        .background {
            // The artwork's own colour, fading into the app's black.
            ZStack(alignment: .top) {
                Color.bg
                LinearGradient(colors: [(Ambient.shared.color(art) ?? .clear).opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 620)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task(id: art) { await Ambient.shared.load(art) }
        .confirmationDialog("Delete “\(title.displayTitle)”?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { lib.delete(list); dismiss() }
        } message: { Text("\(Bytes.text(here.map(\.size).reduce(0, +))). There’s no Trash on a phone: it’s gone for good.") }
    }

    private func header(_ art: URL?) -> some View {
        FileImage(url: art, maxPixel: 1600, label: art == nil ? title.displayTitle : "")
            .frame(height: 300)
            .visualEffect { c, g in
                // Pulling down stretches the picture; scrolling up lets it drift a little slower than the page.
                let y = g.frame(in: .scrollView(axis: .vertical)).minY
                return c.scaleEffect(y > 0 ? 1 + y / 300 : 1, anchor: .bottom).offset(y: y < 0 ? -y * 0.35 : 0)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                Group {
                    if let logo = lib.logo(title.meta) {
                        FileImage(url: logo, maxPixel: 800, fit: true).frame(width: 230, height: 84).shadow(color: .black.opacity(0.7), radius: 12, y: 3)
                    } else if art != nil {
                        Text(title.displayTitle).font(.system(size: 30, weight: .bold)).shadow(color: .black.opacity(0.7), radius: 10)
                    }
                }
                .padding(.horizontal, 16)
            }
    }

    private func facts(_ it: Item) -> some View {
        HStack(spacing: 8) {
            if let y = title.displayYear { Text(String(y)) }
            if let r = title.meta?.rating { Label(String(format: "%.1f", r), systemImage: "star.fill").labelStyle(.titleAndIcon).foregroundStyle(Color.accent) }
            if title.type == .show { Text(seasons.count > 1 ? "\(seasons.count) seasons" : "\(title.episodes.count) episode\(title.episodes.count == 1 ? "" : "s")") }
            else { Text(formatDuration(it.probe.duration)) }
            ForEach(it.badges.prefix(3), id: \.self) { b in
                Text(b).font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2.5)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.35)))
            }
        }
        .font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
    }

    private func play(_ it: Item) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { Haptic.play(); lib.play(it) } label: {
                Label(title.playLabel, systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).frame(height: 50)
                    .background(Color.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).foregroundStyle(.black)
            }
            .buttonStyle(PressStyle(scale: 0.98))
            if it.inProgress {
                HStack(spacing: 10) {
                    Progress(value: it.progress).clipShape(Capsule())
                    Text("\(formatDuration(max(60, it.probe.duration - it.resume))) left").font(.caption).foregroundStyle(Color.dim).fixedSize()
                }
            }
            HStack(spacing: 0) {
                let all = list.allSatisfy(\.watched)
                if it.inProgress { action("Start Over", "arrow.counterclockwise") { lib.play(it, fromStart: true) } }
                action(all ? "Watched" : "Mark Watched", all ? "checkmark.circle.fill" : "checkmark.circle", tint: all ? .accent : .white) { lib.setWatched(list, !all) }
                if here.count < list.count { action("Keep", "arrow.down.circle") { Remote.shared.keep(list, title: title.displayTitle) } }
                if !Devices.shared.peers.isEmpty, !here.isEmpty {
                    Menu { SendButtons(items: here, title: title.displayTitle) } label: { actionLabel("Send", "arrow.up.forward.circle", .white) }.frame(maxWidth: .infinity)
                }
                if !here.isEmpty { action("Delete", "trash") { deleting = true } }
            }
        }
    }

    private func action(_ name: String, _ icon: String, tint: Color = .white, _ run: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); run() } label: { actionLabel(name, icon, tint) }.buttonStyle(PressStyle(scale: 0.92)).frame(maxWidth: .infinity)
    }

    private func actionLabel(_ name: String, _ icon: String, _ tint: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 21)).foregroundStyle(tint).frame(height: 24).contentTransition(.symbolEffect(.replace))
            Text(name).font(.caption2).foregroundStyle(Color.dim)
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }

    @ViewBuilder private var about: some View {
        let m = title.meta
        VStack(alignment: .leading, spacing: 10) {
            if let o = m?.overview {
                Text(o).font(.callout).foregroundStyle(.white.opacity(0.88)).lineLimit(expanded ? nil : 4)
                    .contentShape(Rectangle()).onTapGesture { withAnimation(.spring(duration: 0.35)) { expanded.toggle() } }
            }
            if let g = m?.genres, !g.isEmpty { Text(g.prefix(4).joined(separator: " · ")).font(.caption.weight(.medium)).foregroundStyle(Color.dim) }
            if let c = m?.cast, !c.isEmpty { credit("Starring", c.prefix(4).joined(separator: ", ")) }
            if let d = m?.director, !d.isEmpty { credit(title.type == .show ? "Created by" : "Directed by", d.prefix(2).joined(separator: ", ")) }
        }
    }

    private func credit(_ role: String, _ names: String) -> some View {
        (Text(role + "  ").foregroundStyle(Color.dim) + Text(names).foregroundStyle(.white.opacity(0.85))).font(.caption)
    }

    private var episodes: some View {
        let current = season ?? title.item.season ?? seasons.first ?? 1
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Episodes").font(.title3.weight(.semibold))
                Spacer()
                if seasons.count > 1 {
                    Menu {
                        ForEach(seasons, id: \.self) { s in Button(seasonName(s)) { withAnimation(.spring(duration: 0.35)) { season = s } } }
                    } label: {
                        Label(seasonName(current), systemImage: "chevron.down").labelStyle(.titleAndIcon).font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 6).background(.white.opacity(0.1), in: Capsule())
                    }
                    .foregroundStyle(.white)
                }
            }
            ForEach(title.episodes.filter { ($0.season ?? 1) == current }) { e in
                let m = title.meta?.episode(e.season, e.episode)
                Button { Haptic.play(); lib.play(e) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        FileImage(url: lib.episodeArt(e, title.meta), maxPixel: 500)
                            .frame(width: 132, height: 74)
                            .overlay { Image(systemName: "play.fill").font(.footnote).padding(8).background(.black.opacity(0.5), in: Circle()).opacity(e.id == title.item.id ? 1 : 0) }
                            .overlay(alignment: .bottom) { if e.inProgress { Progress(value: e.progress) } }
                            .overlay(alignment: .topTrailing) { if e.watched { WatchedMark() } }
                            .overlay(alignment: .topLeading) { if e.away != nil && !here.isEmpty { AwayMark() } }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(e.episode ?? 0). " + (m?.name.orNil ?? "Episode \(e.episode ?? 0)")).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                            Text("\(formatDuration(e.probe.duration)) · \(Bytes.text(e.size))").font(.caption).foregroundStyle(Color.dim)
                            if let o = m?.overview, !o.isEmpty { Text(o).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(2).multilineTextAlignment(.leading) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .contextMenu {
                    Button("Play from the Start", systemImage: "arrow.counterclockwise") { lib.play(e, fromStart: true) }
                    Button(e.watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: e.watched ? "circle" : "checkmark.circle") { lib.setWatched([e], !e.watched) }
                    if e.away != nil {
                        Button("Keep on This \(Keep.device)…", systemImage: "arrow.down.circle") { Remote.shared.keep([e], title: "\(title.displayTitle) \(e.epLabel)") }
                    } else {
                        SendButtons(items: [e], title: "\(title.displayTitle) \(e.epLabel)")
                        Button("Delete", systemImage: "trash", role: .destructive) { lib.delete([e]) }
                    }
                }
            }
        }
    }
}
