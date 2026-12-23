import Foundation
import ImageIO

// The parts of the library every Apple build shares (the Mac app and the iPhone app each have their own `Library`).

actor AsyncSemaphore {
    private var count: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { count = n }
    func wait() async {
        if count > 0 { count -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func signal() {
        if waiters.isEmpty { count += 1 } else { waiters.removeFirst().resume() }
    }
}

struct FileEntry: Sendable {
    let url: URL
    let size: Int64
    let mtime: Double
    let created: Date
    var key: String { "\(url.path)|\(size)|\(Int(mtime))" }
}

extension Library {
    nonisolated static let videoExt: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "wmv", "flv"]
    nonisolated static let minSeconds = 30.0

    nonisolated static func walk(_ roots: [URL]) -> [FileEntry] {
        var out: [FileEntry] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let skip = try! NSRegularExpression(pattern: #"^(node_modules|\.git|\.Trash)$|\.(photoslibrary|fcpbundle|imovielibrary|tvlibrary)$"#, options: .caseInsensitive)
        for root in roots {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                let v = try? url.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true {
                    if e.level > 5 || url.lastPathComponent.matches(skip) { e.skipDescendants() }
                    continue
                }
                let name = url.lastPathComponent
                guard videoExt.contains(url.pathExtension.lowercased()), !name.matches(Parser.sample) else { continue }
                out.append(FileEntry(url: url, size: Int64(v?.fileSize ?? 0),
                                     mtime: v?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                     created: v?.creationDate ?? .distantPast))
            }
        }
        return out
    }

    /// Tiles from files: a film or clip each, and one per show with its episodes in order.
    nonisolated static func group(_ items: [Item], meta: (Item) -> Meta?) -> [Title] {
        var shows: [String: Title] = [:]
        var order: [String] = []
        var out: [Title] = []
        for it in items {
            if let key = it.showKey {
                if shows[key] == nil {
                    shows[key] = Title(id: "show:" + key, type: .show, title: it.title, item: it, meta: meta(it), added: it.added)
                    order.append(key)
                }
                shows[key]!.episodes.append(it)
            } else {
                out.append(Title(id: it.id, type: it.kind == .movie ? .movie : .video, title: it.title, item: it,
                                 meta: meta(it), added: it.added, played: it.lastPlayed))
            }
        }
        for key in order {
            var s = shows[key]!
            s.episodes.sort { (seasonOrder($0.season), $0.episode ?? 0) < (seasonOrder($1.season), $1.episode ?? 0) }
            s.added = s.episodes.map(\.added).max() ?? s.added
            s.played = s.episodes.compactMap(\.lastPlayed).max()
            s.item = Library.nextEpisode(s.episodes)
            out.append(s)
        }
        return out
    }

    /// For a show's lookup: the highest episode number you have in each season.
    nonisolated static func have(_ items: [Item], show key: String?) -> [Int: Int] {
        guard let key else { return [:] }
        var out: [Int: Int] = [:]
        for it in items where it.showKey == key { let s = it.season ?? 1; out[s] = max(out[s] ?? 0, it.episode ?? 0) }
        return out
    }

    /// Specials (season 0) come after the seasons, so a show starts at S1 E1.
    nonisolated static func seasonOrder(_ s: Int?) -> Int { s == 0 ? 1000 : s ?? 1 }

    nonisolated static func nextEpisode(_ eps: [Item]) -> Item {
        // Follow the episode played last: resume it if it's unfinished, else the next unwatched one after it. (Taking the
        // latest *unfinished* episode instead let an old one started by mistake win over the ones finished since.)
        if let last = eps.filter({ $0.lastPlayed != nil }).max(by: { $0.lastPlayed! < $1.lastPlayed! }) {
            if last.inProgress { return last }
            let i = eps.firstIndex { $0.id == last.id }!
            if let next = eps[(i + 1)...].first(where: { !$0.watched }) { return next }
        }
        if let i = eps.lastIndex(where: { $0.watched || $0.lastPlayed != nil }) {
            return eps[(i + 1)...].first { !$0.watched } ?? eps[i]
        }
        return eps.first { !$0.watched } ?? eps[0]
    }

    nonisolated static let metaVersion = 8

    /// `have`: for a show, the highest episode number you have in each season. A search result whose episode list stops
    /// short of them (the OVA when you have the series, say) gives way to the next likely one.
    nonisolated static func cinemeta(title: String, year: Int?, series: Bool, name: String, have: [Int: Int] = [:]) async throws -> Meta? {
        let type = series ? "series" : "movie"
        let q = title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? title
        let search = try await json("https://v3-cinemeta.strem.io/catalog/\(type)/top/search=\(q).json")
        let results = search["metas"] as? [[String: Any]] ?? []
        let candidates = results.map { r in (r["name"] as? String ?? "", Int((r["releaseInfo"] as? String ?? "").prefix(4))) }
        let ranked = rankMatches(candidates, title: title, year: year, series: series)
        guard !ranked.isEmpty else { return nil }
        func id(_ i: Int) -> String? { results[i]["imdb_id"] as? String ?? results[i]["id"] as? String }
        var imdb: String?, detail: [String: Any] = [:]
        let needed = have.filter { $0.key > 0 }
        for (n, i) in ranked.prefix(series && !needed.isEmpty ? 3 : 1).enumerated() {
            guard let cid = id(i) else { continue }
            let d = (try await json("https://v3-cinemeta.strem.io/meta/\(type)/\(cid).json"))["meta"] as? [String: Any] ?? results[i]
            if n == 0 || imdb == nil { imdb = cid; detail = d }
            if needed.isEmpty || covers(d, needed) { imdb = cid; detail = d; break }
        }
        guard let imdb else { return nil }
        var m = Meta()
        m.imdbID = imdb
        m.tmdbTitle = (detail["name"] as? String).map(htmlText)
        m.year = Int((detail["releaseInfo"] as? String ?? detail["year"] as? String ?? "").prefix(4))
        m.overview = (detail["description"] as? String).map(htmlText)
        m.rating = Double(detail["imdbRating"] as? String ?? "")
        m.genres = (detail["genres"] as? [String] ?? detail["genre"] as? [String])?.map(htmlText)
        m.cast = (detail["cast"] as? [String])?.map(htmlText)
        m.director = (detail["director"] as? [String])?.map(htmlText)
        func text(_ k: String) -> String? { (detail[k] as? String).map(htmlText)?.trimmed.orNil }
        m.writer = (detail["writer"] as? [String])?.map(htmlText).filter { !$0.isEmpty }.orNil
        m.country = text("country")
        m.awards = text("awards")
        m.status = text("status")
        m.runtime = text("runtime")
        m.released = text("released")
        m.version = metaVersion
        let trailerIDs = (detail["trailers"] as? [[String: Any]])?.compactMap { $0["source"] as? String }
            ?? (detail["trailerStreams"] as? [[String: Any]])?.compactMap { $0["ytId"] as? String }
        m.trailers = trailerIDs?.isEmpty == false ? trailerIDs : nil
        func int(_ v: Any?) -> Int? { (v as? Int) ?? Int(v as? String ?? "") }
        if series, let videos = detail["videos"] as? [[String: Any]] {
            m.episodes = videos.compactMap { v in
                guard let s = int(v["season"]), let e = int(v["episode"] ?? v["number"]), s >= 0 else { return nil }
                let name = htmlText(v["name"] as? String ?? v["title"] as? String ?? "").trimmed
                let ov = (v["overview"] as? String ?? v["description"] as? String).map(htmlText)?.trimmed
                return EpisodeMeta(season: s, episode: e, name: name, overview: ov?.isEmpty == false ? ov : nil,
                                   still: v["thumbnail"] as? String,
                                   aired: v["firstAired"] as? String ?? v["released"] as? String,
                                   rating: Double(v["rating"] as? String ?? "") ?? (v["rating"] as? Double))
            }
        }
        m.backdrop = await saveImage("https://images.metahub.space/background/large/\(imdb)/img", "\(name)-b.jpg")
        m.poster = await saveImage("https://images.metahub.space/poster/medium/\(imdb)/img", "\(name)-p.jpg")
        m.logo = await saveImage("https://images.metahub.space/logo/medium/\(imdb)/img", "\(name)-l.png")
        return m
    }

    /// Which search result (if any) is really this title. Mirrors Library.ChooseMatch in core/Minicine.Core.
    nonisolated static func chooseMatch(_ results: [(String, Int?)], title: String, year: Int?, series: Bool) -> Int? {
        rankMatches(results, title: title, year: year, series: series).first
    }

    /// Words that make a search result a different release of the same story: "Kiss x Sis OVA", "… The Movie".
    nonisolated static let otherRelease: Set<String> = ["ova", "ovas", "oav", "oad", "ona", "movie", "film", "special", "specials", "recap", "gekijouban"]

    /// The search results that could be this title, likeliest first. With a year, the year must match (±1). Without one,
    /// a film's name must mostly match; a show keeps every result, because Cinemeta also searches alternate titles
    /// ("Shingeki no Kyojin" finds "Attack on Titan"). Then: an exact name first, and a result that is (or isn't) an
    /// OVA / film / special when the title isn't (or is) goes last; otherwise Cinemeta's order.
    nonisolated static func rankMatches(_ results: [(String, Int?)], title: String, year: Int?, series: Bool) -> [Int] {
        func words(_ s: String) -> Set<String> { Set(Item.normalize(s).split(separator: " ").map(String.init)) }
        let want = words(title), wantName = Item.normalize(title)
        func similarity(_ i: Int) -> Double {
            let got = words(results[i].0)
            return Double(want.intersection(got).count) / Double(max(1, want.union(got).count))
        }
        var idx = Array(results.indices)
        if let y = year { idx = idx.filter { results[$0].1.map { abs($0 - y) <= 1 } ?? false } }
        else if !series { idx = idx.filter { similarity($0) > 0.6 } }
        func score(_ i: Int) -> Double {
            let got = words(results[i].0)
            let mismatch = got.symmetricDifference(want).intersection(otherRelease).count
            return (Item.normalize(results[i].0) == wantName ? 2 : 0) - Double(mismatch) - 0.01 * Double(i)
        }
        return idx.sorted { score($0) > score($1) }
    }

    /// Whether a show's Cinemeta entry has the episodes you have (season → highest episode number).
    nonisolated static func covers(_ detail: [String: Any], _ have: [Int: Int]) -> Bool {
        func int(_ v: Any?) -> Int? { (v as? Int) ?? Int(v as? String ?? "") }
        var top: [Int: Int] = [:]
        for v in detail["videos"] as? [[String: Any]] ?? [] {
            guard let s = int(v["season"]), let e = int(v["episode"] ?? v["number"]) else { continue }
            top[s] = max(top[s] ?? 0, e)
        }
        return have.allSatisfy { (top[$0.key] ?? 0) >= $0.value }
    }

    /// Cinemeta text sometimes arrives HTML-escaped ("O&apos;Dea"). Mirrors Util.Text in core/Minicine.Core.
    nonisolated static func htmlText(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (k, v) in ["&apos;": "'", "&#39;": "'", "&quot;": "\"", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] { out = out.replacingOccurrences(of: k, with: v) }
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let r = Range(m.range, in: out), let hr = Range(m.range(at: 1), in: out), let nr = Range(m.range(at: 2), in: out),
                      let code = UInt32(out[nr], radix: out[hr].isEmpty ? 10 : 16), let u = UnicodeScalar(code) else { continue }
                out.replaceSubrange(r, with: String(Character(u)))
            }
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }

    nonisolated static func prefetchStills(_ urls: [URL]) async {
        for u in urls {
            let file = Stills.file(for: u)
            if FileManager.default.fileExists(atPath: file.path) { continue }
            if let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, d.count > 1000 {
                try? d.write(to: file)
            }
        }
    }

    nonisolated static func json(_ url: String) async throws -> [String: Any] {
        let (d, r) = try await URLSession.shared.data(from: URL(string: url)!)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
    }

    nonisolated static func saveImage(_ url: String, _ file: String) async -> String? {
        let dest = Paths.art.appending(path: file)
        if FileManager.default.fileExists(atPath: dest.path) { return file }
        guard let (d, r) = try? await URLSession.shared.data(from: URL(string: url)!),
              (r as? HTTPURLResponse)?.statusCode == 200, d.count > 1000, CGImageSourceCreateWithData(d as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true else { return nil }
        try? d.write(to: dest)
        return file
    }
}

/// Where a downloaded episode still is kept (the same name on every device, so transfers can carry it).
enum Stills {
    static func file(for remote: URL) -> URL { Paths.art.appending(path: "still-\(md5(remote.absoluteString).prefix(16)).jpg") }
}
