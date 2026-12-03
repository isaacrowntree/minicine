import AppKit
import CoreServices
import Foundation

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let data = ProcessInfo.processInfo.environment["REEL_DATA"].map { URL(fileURLWithPath: $0) }
        ?? home.appending(path: "Library/Application Support/Reel")
    static let thumbs = data.appending(path: "thumbs")
    static let art = data.appending(path: "art")
    static let cache = data.appending(path: "library-cache.json")
    static let state = data.appending(path: "state.json")
    static let watchLater = ProcessInfo.processInfo.environment["REEL_WATCH_LATER"].map { URL(fileURLWithPath: $0) }
        ?? home.appending(path: "Library/Application Support/com.colliderli.iina/watch_later")
    static let iinaCLI = "/Applications/IINA.app/Contents/MacOS/iina-cli"
}

enum Shell {
    static func tool(_ name: String) -> String? {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String], timeout: Double = 60) async -> (Data, Int32) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: (Data(), -1)); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                cont.resume(returning: (data, p.terminationStatus))
            }
        }
    }
}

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

@MainActor @Observable
final class Library {
    private(set) var items: [Item] = []
    private(set) var titles: [Title] = []
    private(set) var scanning = false
    private(set) var loaded = false
    /// False until the user has answered "where do your videos live?" (or skipped it).
    private(set) var onboarded = false
    var toast: String?
    var toastItem: Item?
    var roots: [URL] {
        didSet {
            UserDefaults.standard.set(roots.map(\.path), forKey: "roots")
            startWatching()
            Task { await scan() }
        }
    }

    private struct Cache: Codable { var probes: [String: Probe] = [:]; var meta: [String: Meta?] = [:] }
    private struct State: Codable {
        var played: [String: Double] = [:]
        var watched: [String: Double]? = [:]
        var rulesByPattern: [String: TrackRule]? = [:]
        var rulesByShow: [String: TrackRule]? = [:]
    }

    @ObservationIgnored private var cache = Cache()
    @ObservationIgnored private var played: [String: Double] = [:]
    @ObservationIgnored private var watched: [String: Double] = [:]
    private(set) var rulesByPattern: [String: TrackRule] = [:]
    private(set) var rulesByShow: [String: TrackRule] = [:]
    let player = Player()
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var rescanPending = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var metaRunning = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    nonisolated static let videoExt: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "wmv", "flv"]
    static let minSeconds = 30.0

    init() {
        // REEL_DIRS=a:b overrides the saved folders for this run only (used for testing).
        let env = ProcessInfo.processInfo.environment["REEL_DIRS"]?.split(separator: ":").map(String.init)
        // Folders are the user's choice: asked on first launch, never assumed. (An install from before that
        // question existed keeps Downloads, which it was already using.)
        if let saved = env ?? UserDefaults.standard.stringArray(forKey: "roots") {
            roots = saved.map { URL(fileURLWithPath: $0) }
            onboarded = true
        } else if FileManager.default.fileExists(atPath: Paths.state.path) {
            roots = [Paths.home.appending(path: "Downloads")]
            onboarded = true
            UserDefaults.standard.set(roots.map(\.path), forKey: "roots")
        } else {
            roots = []
            onboarded = false
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.thumbs, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Paths.art, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: Paths.cache), let c = try? JSONDecoder().decode(Cache.self, from: d) { cache = c }
        if let d = try? Data(contentsOf: Paths.state), let s = try? JSONDecoder().decode(State.self, from: d) {
            played = s.played
            watched = s.watched ?? [:]
            rulesByPattern = s.rulesByPattern ?? [:]
            rulesByShow = s.rulesByShow ?? [:]
        }
        signal(SIGPIPE, SIG_IGN)
        player.lib = self
        Task {
            await scan()
            startWatching()
            player.reattach()
        }
    }

    static func id(for path: String) -> String { String(md5(path).prefix(16)) }

    // MARK: Watched folders

    func finishOnboarding(with folders: [URL]) {
        onboarded = true
        roots = Library.unique(folders)
    }

    func addFolders(_ urls: [URL]) {
        let new = Library.unique(urls).filter { u in !roots.contains { $0.standardizedFileURL == u } }
        if !new.isEmpty { roots += new }
    }

    func removeFolder(_ url: URL) { roots.removeAll { $0 == url } }

    func replaceFolder(_ old: URL, with new: URL) {
        guard let i = roots.firstIndex(of: old), !roots.contains(new.standardizedFileURL) else { return }
        roots[i] = new.standardizedFileURL
    }

    /// Videos Reel found in a folder (including subfolders).
    func videoCount(in folder: URL) -> Int {
        let p = folder.standardizedFileURL.path + "/"
        return items.filter { $0.url.standardizedFileURL.path.hasPrefix(p) }.count
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
    }

    // MARK: Scanning

    func scan() async {
        if scanning { rescanPending = true; return }
        scanning = true
        let roots = self.roots
        let files = await Task.detached(priority: .utility) { Library.walk(roots) }.value
        let missing = files.filter { cache.probes[$0.key]?.tracks == nil }
        let probed = await Library.probeAll(missing.map(\.url))
        for f in missing { if let p = probed[f.url] { cache.probes[f.key] = p } }

        var out: [Item] = []
        for f in files {
            guard let p = cache.probes[f.key], p.duration >= Library.minSeconds else { continue }
            var parsed = Parser.parse(f.url, roots: roots)
            // No year and short: a clip, not a film.
            if parsed.kind == .movie && parsed.year == nil && p.duration < 40 * 60 { parsed.kind = .video }
            let id = Library.id(for: f.url.path)
            out.append(Item(id: id, url: f.url, title: parsed.title, year: parsed.year, season: parsed.season,
                            episode: parsed.episode, kind: parsed.kind, probe: p, size: f.size, added: f.created,
                            resume: Library.resume(for: f.url.path), lastPlayed: playedDate(id), watched: watched[id] != nil))
        }
        if out != items { items = out; rebuild(); ReelShortcuts.updateAppShortcutParameters() }
        saveCache()
        loaded = true
        scanning = false
        if rescanPending {
            rescanPending = false
            await scan()
        } else {
            await fetchMeta()
        }
    }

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

    nonisolated static func probeAll(_ urls: [URL]) async -> [URL: Probe] {
        await withTaskGroup(of: (URL, Probe?).self) { g in
            var res: [URL: Probe] = [:]
            var i = 0
            while i < min(4, urls.count) { let u = urls[i]; g.addTask { (u, await probe(u)) }; i += 1 }
            while let (u, p) = await g.next() {
                if let p { res[u] = p }
                if i < urls.count { let u2 = urls[i]; g.addTask { (u2, await probe(u2)) }; i += 1 }
            }
            return res
        }
    }

    nonisolated static func probe(_ url: URL) async -> Probe? {
        guard let ff = Shell.tool("ffprobe") else { return nil }
        let (data, _) = await Shell.run(ff, ["-v", "error", "-show_streams", "-show_format", "-of", "json", url.path])
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = j["streams"] as? [[String: Any]] else { return nil }
        func str(_ d: [String: Any], _ k: String) -> String { d[k] as? String ?? "" }
        guard let v = streams.first(where: {
            str($0, "codec_type") == "video" && (($0["disposition"] as? [String: Any])?["attached_pic"] as? Int ?? 0) == 0
        }) else { return nil }
        let audio = streams.filter { str($0, "codec_type") == "audio" }
        let side = v["side_data_list"] as? [[String: Any]] ?? []
        let dv = side.contains { str($0, "side_data_type").range(of: "dovi|dolby vision", options: [.regularExpression, .caseInsensitive]) != nil }
            || str(v, "codec_tag_string").lowercased().hasPrefix("dvh")
        let trc = str(v, "color_transfer"), pix = str(v, "pix_fmt")
        let depth = Int(str(v, "bits_per_raw_sample")) ?? (pix.contains("12") ? 12 : pix.contains("10") ? 10 : 8)
        let fmt = j["format"] as? [String: Any] ?? [:]
        var langs: [String] = []
        for a in audio { if let l = (a["tags"] as? [String: Any])?["language"] as? String, !langs.contains(l) { langs.append(l) } }
        var tracks: [Track] = []
        for type in ["audio", "subtitle"] {
            for (i, st) in streams.filter({ str($0, "codec_type") == type }).enumerated() {
                let tags = st["tags"] as? [String: Any] ?? [:]
                let disp = st["disposition"] as? [String: Any] ?? [:]
                tracks.append(Track(type: type == "audio" ? "audio" : "sub", n: i + 1,
                                    lang: tags["language"] as? String ?? "", title: (tags["title"] as? String ?? "").trimmed,
                                    codec: str(st, "codec_name"), channels: st["channels"] as? Int ?? 0,
                                    isDefault: (disp["default"] as? Int ?? 0) == 1, forced: (disp["forced"] as? Int ?? 0) == 1))
            }
        }
        return Probe(
            duration: Double(str(fmt, "duration")) ?? Double(str(v, "duration")) ?? 0,
            width: v["width"] as? Int ?? 0, height: v["height"] as? Int ?? 0,
            codec: str(v, "codec_name"), bitDepth: depth,
            hdr: dv ? "DV" : trc == "smpte2084" ? "HDR10" : trc == "arib-std-b67" ? "HLG" : "",
            channels: audio.map { $0["channels"] as? Int ?? 0 }.max() ?? 0,
            audioLangs: langs,
            subs: streams.filter { str($0, "codec_type") == "subtitle" }.count,
            tracks: tracks)
    }

    /// IINA (mpv) keeps resume points in watch_later/<MD5(path) uppercased>, with a `start=` line.
    nonisolated static func resume(for path: String) -> Double {
        let f = Paths.watchLater.appending(path: md5(path).uppercased())
        guard let s = try? String(contentsOf: f, encoding: .utf8) else { return 0 }
        for line in s.split(separator: "\n") where line.hasPrefix("start=") { return Double(line.dropFirst(6)) ?? 0 }
        return 0
    }

    private func playedDate(_ id: String) -> Date? { played[id].map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// Called when the app comes back to the front (e.g. after closing IINA).
    func refreshResume() {
        guard loaded else { return }
        let next = items.map {
            var i = $0
            i.resume = Library.resume(for: i.url.path)
            i.lastPlayed = playedDate(i.id)
            i.watched = watched[i.id] != nil
            return i
        }
        // Coming back to the app shouldn't redraw anything unless something actually changed.
        guard next != items else { return }
        items = next
        rebuild()
    }

    private func rebuild() {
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
            s.episodes.sort { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
            s.added = s.episodes.map(\.added).max() ?? s.added
            s.played = s.episodes.compactMap(\.lastPlayed).max()
            s.item = Library.nextEpisode(s.episodes)
            out.append(s)
        }
        titles = out
    }

    static func nextEpisode(_ eps: [Item]) -> Item {
        if let ip = eps.filter(\.inProgress).max(by: { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }) { return ip }
        if let i = eps.lastIndex(where: { $0.watched || $0.lastPlayed != nil }) {
            return eps[(i + 1)...].first { !$0.watched } ?? eps[i]
        }
        return eps.first { !$0.watched } ?? eps[0]
    }

    private func meta(_ it: Item) -> Meta? { cache.meta[it.metaKey] ?? nil }

    // MARK: Actions

    func play(_ item: Item, fromStart: Bool = false) {
        markPlayed(item)
        showToast("Opening \(item.kind == .episode ? "\(item.title) \(item.epLabel)" : item.title) in IINA", item: item)
        Task { await player.play(item, fromStart: fromStart) }
    }

    func markPlayed(_ item: Item) {
        played[item.id] = Date().timeIntervalSince1970 * 1000
        saveState()
        update(item.id) { $0.lastPlayed = Date() }
    }

    func item(atPath path: String) -> Item? { items.first { $0.url.path == path } }

    func episode(after item: Item) -> Item? {
        guard let key = item.showKey, let show = titles.first(where: { $0.id == "show:" + key }),
              let i = show.episodes.firstIndex(where: { $0.id == item.id }), i + 1 < show.episodes.count else { return nil }
        return show.episodes[i + 1]
    }

    func isWatched(_ id: String) -> Bool { watched[id] != nil }

    func setWatched(_ list: [Item], _ on: Bool) {
        for it in list {
            if on { watched[it.id] = Date().timeIntervalSince1970 * 1000 } else { watched[it.id] = nil }
        }
        saveState()
        let ids = Set(list.map(\.id))
        items = items.map { var i = $0; if ids.contains(i.id) { i.watched = on }; return i }
        rebuild()
    }

    /// Live position from the player, so progress bars move while you watch.
    func setLiveResume(_ id: String, _ t: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }), abs(items[i].resume - t) >= 5 else { return }
        items[i].resume = t
        rebuild()
    }

    private func update(_ id: String, _ f: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i])
        rebuild()
    }

    /// Moves the files to the Trash. A release folder (not one of the library roots) goes too once nothing else in it is a video.
    func trash(_ list: [Item]) {
        let fm = FileManager.default
        let going = Set(list.map { $0.url.standardizedFileURL.path })
        var targets: [URL] = []
        let rootPaths = Set(roots.map { $0.standardizedFileURL.path })
        for it in list {
            let parent = it.url.deletingLastPathComponent().standardizedFileURL
            let otherVideos = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil))?.contains {
                Library.videoExt.contains($0.pathExtension.lowercased()) && !going.contains($0.standardizedFileURL.path)
            } ?? true
            let target = !rootPaths.contains(parent.path) && !otherVideos ? parent : it.url
            if !targets.contains(target) { targets.append(target) }
        }
        NSWorkspace.shared.recycle(targets) { [weak self] _, err in
            Task { @MainActor in
                if let err { self?.showToast("Couldn’t move to Trash: \(err.localizedDescription)") }
                else { self?.showToast("Moved \(list.count == 1 ? list[0].title : "\(list.count) files") to the Trash") }
                await self?.scan()
            }
        }
    }

    /// What will be removed, for the confirmation dialog.
    func trashDescription(_ list: [Item]) -> String {
        let size = ByteCountFormatter.string(fromByteCount: list.map(\.size).reduce(0, +), countStyle: .file)
        return "\(list.count) file\(list.count == 1 ? "" : "s"), \(size). You can restore from the Trash."
    }

    // MARK: Audio / subtitle choice

    /// What Reel will ask IINA to play, and why.
    func trackChoice(_ item: Item) -> TrackChoice {
        TrackPicker.choose(item, pattern: rulesByPattern[item.trackSignature], show: item.showKey.flatMap { rulesByShow[$0] })
    }

    /// Remembers a choice for this exact track pattern (and for the show, as a looser fallback).
    func setTrackRule(_ item: Item, audio: Track?, sub: Track?, subOff: Bool) {
        let rule = TrackRule(audio: audio.map(TrackRef.init), sub: subOff ? nil : sub.map(TrackRef.init), subOff: subOff)
        rulesByPattern[item.trackSignature] = rule
        if let k = item.showKey { rulesByShow[k] = rule }
        saveState()
    }

    func clearTrackRule(_ item: Item) {
        rulesByPattern[item.trackSignature] = nil
        if let k = item.showKey { rulesByShow[k] = nil }
        saveState()
    }

    func forgetTrackRules() {
        rulesByPattern = [:]
        rulesByShow = [:]
        saveState()
    }

    /// Track change made inside IINA while playing: remember it the same way.
    func learnTracks(_ item: Item, aid: Int?, sid: Int?) {
        let a = item.audioTracks.first { $0.n == aid }
        let s = item.subTracks.first { $0.n == sid }
        let current = trackChoice(item)
        guard a?.n != current.audio?.n || s?.n != current.sub?.n || (sid == nil) != current.subOff else { return }
        setTrackRule(item, audio: a ?? current.audio, sub: s, subOff: sid == nil)
    }

    func reveal(_ item: Item) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }

    /// Every toast, for the test driver.
    @ObservationIgnored var onToast: ((String) -> Void)?

    func showToast(_ s: String, item: Item? = nil) {
        onToast?(s)
        toast = s
        toastItem = item
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2.4)); if !Task.isCancelled { toast = nil } }
    }

    // MARK: Watching

    func startWatching() {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let lib = Unmanaged<Library>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in lib.scheduleRescan() }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, roots.map(\.path) as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    func scheduleRescan() {
        debounce?.cancel()
        debounce = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { await scan() } }
    }

    // MARK: Persistence

    private func saveCache() {
        let c = cache
        Task.detached(priority: .utility) { try? JSONEncoder().encode(c).write(to: Paths.cache, options: .atomic) }
    }

    private func saveState() {
        let st = State(played: played, watched: watched, rulesByPattern: rulesByPattern, rulesByShow: rulesByShow)
        try? JSONEncoder().encode(st).write(to: Paths.state, options: .atomic)
    }

    // MARK: Artwork & descriptions (Cinemeta: free, no API key; images via metahub)

    func fetchMeta() async {
        guard !metaRunning else { return }
        metaRunning = true
        defer { metaRunning = false }
        var seen = Set<String>()
        for it in items where it.kind != .video {
            let k = it.metaKey
            if seen.contains(k) { continue }
            if let existing = cache.meta[k], (existing?.version ?? 0) >= Library.metaVersion || existing == nil { continue }
            seen.insert(k)
            do {
                let m = try await Library.cinemeta(title: it.title, year: it.year, series: it.kind == .episode, name: String(md5(k).prefix(12)))
                cache.meta.updateValue(m, forKey: k)
                saveCache()
                rebuild()
                await prefetchStills(for: it, meta: m)
            } catch {
                // Network trouble: leave uncached so the next scan retries.
            }
        }
        // Shows looked up earlier: make sure their episode stills are on disk too (offline-ready).
        for t in titles where t.type == .show { await prefetchStills(for: t.item, meta: t.meta) }
    }

    nonisolated static let metaVersion = 7

    nonisolated static func cinemeta(title: String, year: Int?, series: Bool, name: String) async throws -> Meta? {
        let type = series ? "series" : "movie"
        let q = title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? title
        let search = try await json("https://v3-cinemeta.strem.io/catalog/\(type)/top/search=\(q).json")
        let results = search["metas"] as? [[String: Any]] ?? []
        let candidates = results.map { r in (r["name"] as? String ?? "", Int((r["releaseInfo"] as? String ?? "").prefix(4))) }
        guard let idx = chooseMatch(candidates, title: title, year: year, series: series) else { return nil }
        let pick: [String: Any]? = results[idx]
        guard let imdb = pick?["imdb_id"] as? String ?? pick?["id"] as? String else { return nil }
        let detail = (try await json("https://v3-cinemeta.strem.io/meta/\(type)/\(imdb).json"))["meta"] as? [String: Any] ?? pick ?? [:]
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
                guard let s = int(v["season"]), let e = int(v["episode"] ?? v["number"]), s > 0 else { return nil }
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

    /// Which search result (if any) is really this title. With a year, the year must match (±1). Without one, a film's
    /// name must mostly match; a show takes the first result, because Cinemeta also searches alternate titles.
    /// Mirrors Library.ChooseMatch in core/Reel.Core.
    nonisolated static func chooseMatch(_ results: [(String, Int?)], title: String, year: Int?, series: Bool) -> Int? {
        guard !results.isEmpty else { return nil }
        if let y = year { return results.firstIndex { r in r.1.map { abs($0 - y) <= 1 } ?? false } }
        if series { return 0 }
        let want = Set(Item.normalize(title).split(separator: " ").map(String.init))
        return results.firstIndex { r in
            let got = Set(Item.normalize(r.0).split(separator: " ").map(String.init))
            return Double(want.intersection(got).count) / Double(max(1, want.union(got).count)) > 0.6
        }
    }

    /// Cinemeta text sometimes arrives HTML-escaped ("O&apos;Dea"). Mirrors Util.Text in core/Reel.Core.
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

    /// Downloads the stills for the episodes you actually have, so a show's page works offline (on a plane)
    /// even if it's never been opened.
    func prefetchStills(for it: Item, meta: Meta?) async {
        guard it.kind == .episode, let meta, let key = it.showKey else { return }
        let have = Set(items.filter { $0.showKey == key }.map { "\($0.season ?? 1)x\($0.episode ?? 0)" })
        let urls = (meta.episodes ?? []).filter { have.contains("\($0.season)x\($0.episode)") }.compactMap { $0.still.flatMap(URL.init(string:)) }
        await Library.prefetchStills(urls)
    }

    nonisolated static func prefetchStills(_ urls: [URL]) async {
        for u in urls {
            let file = await MainActor.run { ImageStore.cacheFile(for: u) }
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
              (r as? HTTPURLResponse)?.statusCode == 200, d.count > 1000, NSImage(data: d) != nil else { return nil }
        try? d.write(to: dest)
        return file
    }
}
