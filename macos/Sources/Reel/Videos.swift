import SwiftUI

/// A video found on YouTube (recaps, season trailers), listed for the user to choose from.
struct WebVideo: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let channel: String
    let duration: Double?
    var thumbnail: URL { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg")! }
}

/// YouTube search through yt-dlp (no API key). Results are cached for the session; nothing is chosen automatically.
@MainActor @Observable
final class VideoSearch {
    static let shared = VideoSearch()
    private(set) var results: [String: [WebVideo]] = [:]
    private(set) var loading: Set<String> = []
    static var available: Bool { Shell.tool("yt-dlp") != nil }

    func search(_ query: String) async {
        guard results[query] == nil, !loading.contains(query), let yt = Shell.tool("yt-dlp") else { return }
        loading.insert(query)
        defer { loading.remove(query) }
        let (data, _) = await Shell.run(yt, ["--flat-playlist", "--no-warnings", "-J", "ytsearch10:\(query)"], timeout: 30)
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = j["entries"] as? [[String: Any]] else { results[query] = []; return }
        results[query] = entries.compactMap { e in
            guard let id = e["id"] as? String, let t = e["title"] as? String else { return nil }
            return WebVideo(id: id, title: t, channel: e["channel"] as? String ?? e["uploader"] as? String ?? "", duration: e["duration"] as? Double)
        }
    }
}

/// On a show's page: recaps of the season before the one you're up to, and trailers for the one you're on.
struct RecapsSection: View {
    let show: String
    let season: Int
    let play: (WebVideo) -> Void
    private var search: VideoSearch { .shared }

    private var queries: [(label: String, query: String)] {
        (season > 1 ? [("Season \(season - 1) recaps", "\(show) season \(season - 1) recap")] : [])
            + [("Season \(season) trailers", "\(show) season \(season) trailer")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(season > 1 ? "Recaps & trailers" : "Trailers").font(.system(size: 20, weight: .semibold))
                Text("from YouTube · choose one to watch").font(.system(size: 13)).foregroundStyle(Color.dim)
            }
            if !VideoSearch.available {
                Text("Install yt-dlp to find recaps and trailers: brew install yt-dlp").font(.system(size: 13)).foregroundStyle(Color.dim)
            }
            ForEach(queries, id: \.query) { q in
                VStack(alignment: .leading, spacing: 8) {
                    Text(q.label.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1).foregroundStyle(Color.dim)
                    if let list = search.results[q.query] {
                        if list.isEmpty { Text("Nothing found.").font(.system(size: 13)).foregroundStyle(Color.dim) }
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(list) { v in VideoCard(video: v) { play(v) } }
                            }
                            .padding(.vertical, 4)
                        }
                        .scrollIndicators(.hidden)
                    } else if VideoSearch.available {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Searching…").foregroundStyle(Color.dim) }
                            .font(.system(size: 13))
                    }
                }
                .task(id: q.query) { await search.search(q.query) }
            }
        }
    }
}

struct VideoCard: View {
    let video: WebVideo
    let play: () -> Void
    @State private var hover = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: video.thumbnail) { img in img.resizable().scaledToFill() } placeholder: { Color.panel.overlay(Shimmer()) }
                .frame(width: 220, height: 124)
                .overlay(alignment: .bottomTrailing) {
                    if let d = video.duration {
                        Text(clock(d)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4)).padding(6)
                    }
                }
                .overlay {
                    if hover {
                        Image(systemName: "play.fill").font(.system(size: 18, weight: .bold))
                            .frame(width: 44, height: 44).background(Color.black.opacity(0.6), in: Circle())
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(video.title).font(.system(size: 13, weight: .medium)).lineLimit(2).frame(width: 220, alignment: .leading)
            Text(video.channel).font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(1)
        }
        .scaleEffect(hover ? 1.03 : 1)
        .animation(Motion.snappy, value: hover)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: play)
        .help(video.title)
    }
}
