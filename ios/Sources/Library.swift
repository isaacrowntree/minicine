import Foundation
import Observation
import UIKit

/// On the phone the library is the app's own Documents folder: what other Minicines send, plus anything dropped in
/// with the Files app or a cable. Paths are kept relative to it (the folder's full path changes between installs).
enum Paths {
    /// Under test (debug builds, MINICINE_DRIVER set) everything lives in a scratch folder the suite fills, so the real
    /// library on that device is never touched.
    static let scratch: URL? = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MINICINE_DRIVER"] != nil { return FileManager.default.temporaryDirectory.appending(path: "minicine-driver") }
        #endif
        return nil
    }()
    static let documents = scratch?.appending(path: "videos") ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let data = scratch?.appending(path: "data") ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Minicine")
    static let thumbs = data.appending(path: "thumbs")
    static let art = data.appending(path: "art")
    static let cache = data.appending(path: "library-cache.json")
    static let state = data.appending(path: "state.json")
    private static let root = documents.resolvingSymlinksInPath().path

    static func rel(_ url: URL) -> String {
        let p = url.resolvingSymlinksInPath().path
        return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : url.lastPathComponent
    }
}

@MainActor @Observable
final class Library: TransferHost {
    private(set) var items: [Item] = []
    private(set) var titles: [Title] = []
    private(set) var scanning = false
    private(set) var loaded = false
    private(set) var rulesByPattern: [String: TrackRule] = [:]
    private(set) var rulesByShow: [String: TrackRule] = [:]
    /// Videos on a paired computer that's nearby: shown with the rest, played from there (Streaming.swift).
    private(set) var remote: [Item] = []
    @ObservationIgnored private var remoteMeta: [String: Meta] = [:]
    @ObservationIgnored private var remotePattern: [String: TrackRule] = [:]
    @ObservationIgnored private var remoteShow: [String: TrackRule] = [:]
    var toast: String?
    @ObservationIgnored private(set) var toasts: [String] = []     // every message so far (for tests)
    let player = PlayerModel()

    private struct Cache: Codable { var probes: [String: Probe] = [:]; var meta: [String: Meta?] = [:] }
    private struct State: Codable {
        var played: [String: Double] = [:]
        var watched: [String: Double] = [:]
        var resume: [String: Double] = [:]
        var rulesByPattern: [String: TrackRule] = [:]
        var rulesByShow: [String: TrackRule] = [:]
    }

    @ObservationIgnored private var cache = Cache()
    @ObservationIgnored private var state = State()
    @ObservationIgnored private var rescanPending = false
    @ObservationIgnored private var metaRunning = false
    @ObservationIgnored private var metaAgain = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var lastSave = Date.distantPast

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.documents, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Paths.thumbs, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Paths.art, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: Paths.cache), let c = try? JSONDecoder().decode(Cache.self, from: d) { cache = c }
        if let d = try? Data(contentsOf: Paths.state), let s = try? JSONDecoder().decode(State.self, from: d) { state = s }
        rulesByPattern = state.rulesByPattern
        rulesByShow = state.rulesByShow
        signal(SIGPIPE, SIG_IGN)
        player.lib = self
        Devices.shared.host = self
        Devices.shared.apply()
        Remote.shared.start(self)
        Task { await scan() }
    }

    static func id(for rel: String) -> String { String(md5(rel).prefix(16)) }
    private static func key(_ f: FileEntry) -> String { "\(Paths.rel(f.url))|\(f.size)|\(Int(f.mtime))" }

    // MARK: Scanning

    func scan() async {
        if scanning { rescanPending = true; return }
        scanning = true
        let files = await Task.detached(priority: .utility) { Library.walk([Paths.documents]) }.value
        // Anything that didn't arrive from another Minicine (which sends the details along) is read with mpv.
        for f in files where cache.probes[Library.key(f)] == nil {
            if let p = await MPVProbe.probe(f.url) { cache.probes[Library.key(f)] = p }
        }
        var out: [Item] = []
        let playable = files.compactMap { f in cache.probes[Library.key(f)].flatMap { $0.duration >= Library.minSeconds ? (f, $0) : nil } }
        let names = Parser.parseAll(playable.map { ($0.0.url, $0.1.duration) }, roots: [Paths.documents])
        for ((f, p), parsed) in zip(playable, names) {
            var parsed = parsed
            if parsed.kind == .movie && parsed.year == nil && p.duration < 40 * 60 { parsed.kind = .video }
            let id = Library.id(for: Paths.rel(f.url))
            out.append(Item(id: id, url: f.url, title: parsed.title, year: parsed.year, season: parsed.season, episode: parsed.episode,
                            kind: parsed.kind, probe: p, size: f.size, added: f.created, resume: state.resume[id] ?? 0,
                            lastPlayed: state.played[id].map { Date(timeIntervalSince1970: $0 / 1000) }, watched: state.watched[id] != nil))
        }
        if out != items { items = out; rebuild() }
        saveCache()
        loaded = true
        scanning = false
        // Artwork comes from the internet: it never holds up a scan (so never a transfer waiting on one).
        if rescanPending { rescanPending = false; await scan() } else { Task { await fetchMeta() } }
    }

    private func rebuild() {
        // A video that's also on this phone is shown once, as the copy here.
        let here = Set(items.map { "\($0.url.lastPathComponent)|\($0.size)" })
        let all = items + remote.filter { !here.contains("\($0.url.lastPathComponent)|\($0.size)") }
        titles = Library.group(all) { (cache.meta[$0.metaKey] ?? nil) ?? remoteMeta[$0.metaKey] }
    }

    func setRemote(_ list: [Item], metas: [String: Meta], pattern: [String: TrackRule], show: [String: TrackRule]) {
        remoteMeta = metas; remotePattern = pattern; remoteShow = show
        if list != remote || !list.isEmpty { remote = list; rebuild() }
    }

    /// Pictures for remote titles have arrived: anything that looked one up is drawn again.
    func artArrived() { artVersion += 1 }
    private(set) var artVersion = 0

    func item(_ id: String) -> Item? { items.first { $0.id == id } ?? remote.first { $0.id == id } }

    private func fetchMeta() async {
        guard !metaRunning else { metaAgain = true; return }
        metaRunning = true
        defer {
            metaRunning = false
            if metaAgain { metaAgain = false; Task { await fetchMeta() } }
        }
        var seen = Set<String>()
        for it in items where it.kind != .video {
            let k = it.metaKey
            if seen.contains(k) { continue }
            if let existing = cache.meta[k], (existing?.version ?? 0) >= Library.metaVersion || existing == nil { continue }
            seen.insert(k)
            guard let m = try? await Library.cinemeta(title: it.title, year: it.year, series: it.kind == .episode, name: String(md5(k).prefix(12)),
                                                              have: Library.have(items, show: it.showKey)) else { continue }
            cache.meta.updateValue(m, forKey: k)
            saveCache()
            rebuild()
        }
    }

    // MARK: Watching

    func play(_ item: Item, fromStart: Bool = false) {
        if item.away == nil {
            state.played[item.id] = Date().timeIntervalSince1970 * 1000
            saveState()
        }
        update(item.id) { $0.lastPlayed = Date() }
        player.play(self.item(item.id) ?? item, fromStart: fromStart)
    }

    func episode(after item: Item) -> Item? {
        guard let key = item.showKey, let show = titles.first(where: { $0.id == "show:" + key }),
              let i = show.episodes.firstIndex(where: { $0.id == item.id }), i + 1 < show.episodes.count else { return nil }
        return show.episodes[i + 1]
    }

    func setResume(_ id: String, _ t: Double, final: Bool = false) {
        if let away = remote.first(where: { $0.id == id }) {
            update(id) { $0.resume = t }
            Remote.shared.mark(away, resume: t, final: final)
            return
        }
        state.resume[id] = t > 1 ? t : nil
        if final || Date().timeIntervalSince(lastSave) > 10 { saveState() }
        update(id) { $0.resume = t }
    }

    func setWatched(_ list: [Item], _ on: Bool) {
        for it in list where it.away == nil { state.watched[it.id] = on ? Date().timeIntervalSince1970 * 1000 : nil }
        saveState()
        let ids = Set(list.map(\.id))
        items = items.map { var i = $0; if ids.contains(i.id) { i.watched = on }; return i }
        for it in list where it.away != nil { Remote.shared.mark(it, watched: on) }
        remote = remote.map { var i = $0; if ids.contains(i.id) { i.watched = on }; return i }
        rebuild()
    }

    private func update(_ id: String, _ f: (inout Item) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { f(&items[i]) }
        else if let i = remote.firstIndex(where: { $0.id == id }) { f(&remote[i]) }
        else { return }
        rebuild()
    }

    /// Deletes the files (there's no Trash on a phone), and a release folder once it holds no other video.
    func delete(_ list: [Item]) {
        let fm = FileManager.default
        for it in list where it.url.isFileURL {
            try? fm.removeItem(at: it.url)
            try? fm.removeItem(at: thumbFile(forVideoAt: it.url))
            state.resume[it.id] = nil
            let parent = it.url.deletingLastPathComponent()
            if parent.resolvingSymlinksInPath() == Paths.documents.resolvingSymlinksInPath() { continue }
            let rest = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            if !rest.contains(where: { Library.videoExt.contains($0.pathExtension.lowercased()) || $0.pathExtension == "minicinepart" }) { try? fm.removeItem(at: parent) }
        }
        saveState()
        Task { await scan() }
    }

    var usedSpace: Int64 { items.map(\.size).reduce(0, +) }

    // MARK: Audio / subtitle choice (same rules as the Mac)

    func trackChoice(_ item: Item) -> TrackChoice {
TrackPicker.choose(item, pattern: rulesByPattern[item.trackSignature] ?? remotePattern[item.trackSignature],
                           show: item.showKey.flatMap { rulesByShow[$0] ?? remoteShow[$0] })
    }

    func setTrackRule(_ item: Item, audio: Track?, sub: Track?, subOff: Bool) {
        let rule = TrackRule(audio: audio.map(TrackRef.init), sub: subOff ? nil : sub.map(TrackRef.init), subOff: subOff)
        rulesByPattern[item.trackSignature] = rule
        if let k = item.showKey { rulesByShow[k] = rule }
        saveState()
    }

    func showToast(_ s: String) {
        toast = s
        toasts.append(s)
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2.6)); if !Task.isCancelled { toast = nil } }
    }

    // MARK: Persistence

    private func saveCache() {
        let c = cache
        Task.detached(priority: .utility) { try? JSONEncoder().encode(c).write(to: Paths.cache, options: .atomic) }
    }

    private func saveState() {
        state.rulesByPattern = rulesByPattern
        state.rulesByShow = rulesByShow
        lastSave = Date()
        try? JSONEncoder().encode(state).write(to: Paths.state, options: .atomic)
    }

    // MARK: Moving videos between devices (Transfer.swift)

    var receiveRoot: URL? { Paths.documents }

    func meta(for item: Item) -> Meta? { cache.meta[item.metaKey] ?? nil }

    func thumbFile(forVideoAt url: URL) -> URL {
        if url.scheme == Remote.scheme, let peer = url.host, url.pathComponents.count >= 3 { return Remote.thumbFile(peer: peer, id: url.pathComponents[1]) }
        return local(thumbFor: url)
    }
    private func local(thumbFor url: URL) -> URL { Paths.thumbs.appending(path: "\(Library.id(for: Paths.rel(url)))-w1920.jpg") }

    func mark(_ id: String, resume: Double?, watched: Bool?) {
        guard let it = items.first(where: { $0.id == id }) else { return }
        if let resume { setResume(id, resume, final: true) }
        if let watched { setWatched([it], watched) }
    }

    func record(for item: Item, light: Bool) async -> Record {
        let parent = item.url.deletingLastPathComponent()
        let inRoot = parent.resolvingSymlinksInPath() == Paths.documents.resolvingSymlinksInPath()
        let mtime = (try? item.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return Record(id: item.id, folder: inRoot ? nil : parent.lastPathComponent, name: item.url.lastPathComponent, size: item.size,
                      mtime: mtime, probe: item.probe, resume: state.resume[item.id] ?? 0, watched: state.watched[item.id] != nil,
                      played: state.played[item.id], metaKey: item.metaKey, signature: item.trackSignature, showKey: item.showKey,
                      patternRule: rulesByPattern[item.trackSignature], showRule: item.showKey.flatMap { rulesByShow[$0] },
                      aux: Engine.auxKeys(item, meta: meta(for: item), thumb: thumbFile(forVideoAt: item.url)))
    }

    func ingest(_ r: Record, meta: Meta?, at url: URL, fresh: Bool) {
        // Films are big and can be sent again: keep them out of iCloud backups.
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        cache.probes["\(Paths.rel(url))|\(v?.fileSize ?? 0)|\(Int(v?.contentModificationDate?.timeIntervalSince1970 ?? 0))"] = r.probe
        if let meta, ((cache.meta[r.metaKey] ?? nil)?.version ?? 0) < (meta.version ?? 0) { cache.meta.updateValue(meta, forKey: r.metaKey) }
        let id = Library.id(for: Paths.rel(url))
        if fresh || (r.played ?? 0) > (state.played[id] ?? 0) {
            if let p = r.played { state.played[id] = p }
            state.watched[id] = r.watched ? (state.watched[id] ?? Date().timeIntervalSince1970 * 1000) : nil
            state.resume[id] = r.resume > 1 ? r.resume : nil
        }
        if let rule = r.patternRule, rulesByPattern[r.signature] == nil { rulesByPattern[r.signature] = rule }
        if let rule = r.showRule, let k = r.showKey, rulesByShow[k] == nil { rulesByShow[k] = rule }
        saveCache()
        saveState()
    }

    func removeMoved(_ list: [Item]) { delete(list) }

    func transferNote(_ s: String) { showToast(s) }
}
