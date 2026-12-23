import Foundation
import Network

// Playing what's on your computer without copying it. When a paired Mac is nearby with Minicine open, its videos join
// this library (Transfer.swift's `catalog`), and one plays by reading the original file from the Mac as it goes
// (`read`). mpv is given a web address on this phone; `StreamProxy` answers it from the encrypted connection, so
// seeking works and nothing travels in the clear. Where you get to goes back to the Mac (`mark`).

extension Item {
    /// For a video that lives on a paired computer: that device, and its id for the video.
    var away: (peer: String, id: String)? {
        guard url.scheme == Remote.scheme, let h = url.host, url.pathComponents.count >= 3 else { return nil }
        return (h, url.pathComponents[1])
    }
}

extension Title {
    var files: [Item] { type == .show ? episodes : [item] }
    /// Nothing of it is on this phone.
    var away: Bool { files.allSatisfy { $0.away != nil } }
}

@MainActor @Observable
final class Remote {
    static let shared = Remote()
    nonisolated static let scheme = "minicine-remote"

    private struct Catalog: Codable { var items: [Record]; var metas: [String: Meta] }

    /// Whether a nearby computer's library is shown here.
    var enabled: Bool = UserDefaults.standard.object(forKey: "playFromComputer") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "playFromComputer"); publish(); if enabled { Task { await refreshAll() } } }
    }
    /// The computers whose libraries are showing now.
    private(set) var showing: [Peer] = []
    @ObservationIgnored private weak var lib: Library?
    @ObservationIgnored private var catalogs: [String: Catalog] = [:]
    @ObservationIgnored private var near: Set<String> = []
    @ObservationIgnored private var fetchingArt: Set<String> = []
    @ObservationIgnored private var lastMark: [String: Date] = [:]
    @ObservationIgnored private var lastRefresh = Date.distantPast

    private static func file(_ peer: String) -> URL { Paths.data.appending(path: "remote-\(peer).json") }

    func start(_ lib: Library) {
        self.lib = lib
        StreamProxy.shared.start()
        Task {
            while true {
                let now = Set(sources.map(\.id))
                if now != near {
                    let new = now.subtracting(near)
                    near = now
                    publish()
                    for p in sources where new.contains(p.id) { await refresh(p) }
                } else if !now.isEmpty, lib.player.item?.away == nil, Date().timeIntervalSince(lastRefresh) > 60 {
                    await refreshAll()
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Paired computers that can be reached right now.
    private var sources: [Peer] { enabled ? Devices.shared.peers.filter { $0.platform == "mac" && Devices.shared.isNearby($0) } : [] }

    func refreshAll() async {
        lastRefresh = Date()
        for p in sources { await refresh(p) }
    }

    private func refresh(_ peer: Peer) async {
        lastRefresh = Date()
        guard let got = try? await Devices.shared.catalog(of: peer) else { return }
        let c = Catalog(items: got.items, metas: got.metas)
        catalogs[peer.id] = c
        if let d = try? JSONEncoder().encode(c) { try? d.write(to: Remote.file(peer.id), options: .atomic) }
        publish()
        await fetchArt(peer, c.items)
    }

    /// Rebuilds what the library shows from the computers that are nearby.
    private func publish() {
        var items: [Item] = [], metas: [String: Meta] = [:], pattern: [String: TrackRule] = [:], show: [String: TrackRule] = [:]
        let from = sources
        for p in from {
            if catalogs[p.id] == nil, let d = try? Data(contentsOf: Remote.file(p.id)) { catalogs[p.id] = try? JSONDecoder().decode(Catalog.self, from: d) }
            guard let c = catalogs[p.id] else { continue }
            metas.merge(c.metas) { a, _ in a }
            // Named the way they would be if they were here, so they land in the same shows and find the same artwork.
            let here: [(Record, URL, URL)] = c.items.compactMap { r in
                guard let name = Wire.safe(r.name), let url = Remote.url(peer: p.id, id: r.id, name: name) else { return nil }
                return (r, url, (Wire.safe(r.folder).map { Paths.documents.appending(path: $0) } ?? Paths.documents).appending(path: name))
            }
            let names = Parser.parseAll(here.map { ($0.2, $0.0.probe.duration) }, roots: [Paths.documents])
            for ((r, url, _), parsed) in zip(here, names) {
                var parsed = parsed
                if parsed.kind == .movie && parsed.year == nil && r.probe.duration < 40 * 60 { parsed.kind = .video }
                items.append(Item(id: "\(p.id):\(r.id)", url: url, title: parsed.title, year: parsed.year, season: parsed.season, episode: parsed.episode,
                                  kind: parsed.kind, probe: r.probe, size: r.size, added: Date(timeIntervalSince1970: r.mtime), resume: r.resume,
                                  lastPlayed: r.played.map { Date(timeIntervalSince1970: $0 / 1000) }, watched: r.watched))
                if let rule = r.patternRule { pattern[r.signature] = rule }
                if let rule = r.showRule, let k = r.showKey { show[k] = rule }
            }
        }
        showing = from.filter { catalogs[$0.id] != nil }
        lib?.setRemote(items, metas: metas, pattern: pattern, show: show)
    }

    private static func url(peer: String, id: String, name: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme; c.host = peer; c.path = "/\(id)/\(name)"
        return c.url
    }

    /// Where a remote video's frame is kept on this phone.
    static func thumbFile(peer: String, id: String) -> URL { Paths.thumbs.appending(path: "\(peer)-\(id)-w1920.jpg") }

    /// Brings over the pictures this phone doesn't have yet: titles' artwork first, then episode stills and frames.
    private func fetchArt(_ peer: Peer, _ records: [Record]) async {
        guard fetchingArt.insert(peer.id).inserted else { return }
        defer { fetchingArt.remove(peer.id) }
        let fm = FileManager.default
        var keys: [String] = [], seen = Set<String>(), frames: [String] = []
        for r in records {
            for k in r.aux {
                if k == "thumb" { if !fm.fileExists(atPath: Remote.thumbFile(peer: peer.id, id: r.id).path) { frames.append(r.id) } }
                else if k.hasPrefix("art/"), let name = Wire.safe(String(k.dropFirst(4))), seen.insert(k).inserted,
                        !fm.fileExists(atPath: Paths.art.appending(path: name).path) { keys.append(k) }
            }
        }
        keys.sort { !$0.hasPrefix("art/still-") && $1.hasPrefix("art/still-") }
        let peerID = peer.id
        let thumbs = Paths.thumbs, art = Paths.art
        let save: @Sendable (String, String?, Data) -> Void = { key, id, data in
            if key == "thumb", let id { try? data.write(to: thumbs.appending(path: "\(peerID)-\(id)-w1920.jpg"), options: .atomic) }
            else if key.hasPrefix("art/"), let name = Wire.safe(String(key.dropFirst(4))) { try? data.write(to: art.appending(path: name), options: .atomic) }
        }
        var at = 0
        while at < keys.count || at < frames.count {
            let k = Array(keys.dropFirst(at).prefix(24)), f = Array(frames.dropFirst(at).prefix(24))
            at += 24
            guard (try? await Devices.shared.art(from: peer, keys: k, ids: f, save: save)) != nil else { return }
            lib?.artArrived()
        }
    }

    /// Where the viewer got to, sent back to the computer the video is on (a few times a minute while playing).
    func mark(_ item: Item, resume: Double? = nil, watched: Bool? = nil, final: Bool = true) {
        guard let a = item.away, let peer = Devices.shared.peers.first(where: { $0.id == a.peer }) else { return }
        if let i = catalogs[a.peer]?.items.firstIndex(where: { $0.id == a.id }) {
            if let resume { catalogs[a.peer]!.items[i].resume = resume; catalogs[a.peer]!.items[i].played = Date().timeIntervalSince1970 * 1000 }
            if let watched { catalogs[a.peer]!.items[i].watched = watched }
        }
        if watched == nil, !final, let last = lastMark[item.id], Date().timeIntervalSince(last) < 10 { return }
        lastMark[item.id] = Date()
        Task { await Devices.shared.mark(a.id, on: peer, resume: resume, watched: watched) }
    }

    /// "Keep on this iPhone": the copy or move question for videos that are still on the computer.
    func keep(_ items: [Item], title: String) {
        let list = items.filter { $0.away != nil }
        guard let a = list.first?.away, let peer = Devices.shared.peers.first(where: { $0.id == a.peer }) else { return }
        let mine = list.filter { $0.away?.peer == a.peer }
        Devices.shared.ask(fetching: mine.compactMap { $0.away?.id }, title: title, size: mine.map(\.size).reduce(0, +), from: peer)
    }

    func name(of item: Item) -> String? { item.away.flatMap { a in Devices.shared.peers.first { $0.id == a.peer }?.name } }
}

/// A web server only this phone can reach, standing between mpv and the encrypted connection to the computer.
final class StreamProxy: @unchecked Sendable {
    static let shared = StreamProxy()
    private let queue = DispatchQueue(label: "minicine.stream", qos: .userInitiated)
    private var listener: NWListener?
    private var port: UInt16 = 0
    /// Part of every address, so another app on the phone can't ask for your videos.
    private let token = Wire.random(12).map { String(format: "%02x", $0) }.joined()

    /// Starts (or restarts, on the same port: listeners don't survive the background).
    func start() {
        queue.async { [self] in
            listener?.cancel()
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
            params.allowLocalEndpointReuse = true
            guard let l = (try? NWListener(using: params)) ?? { params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any); return try? NWListener(using: params) }() else { return }
            l.newConnectionHandler = { [weak self] c in self?.serve(c) }
            l.stateUpdateHandler = { [weak self, weak l] s in if case .ready = s, let p = l?.port?.rawValue { self?.queue.async { self?.port = p } } }
            l.start(queue: queue)
            listener = l
        }
    }

    /// The address mpv plays a remote video from.
    func address(for item: Item) -> String? {
        guard let a = item.away else { return nil }
        let p = queue.sync { port }
        guard p != 0 else { return nil }
        let name = item.url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "video"
        return "http://127.0.0.1:\(p)/\(token)/\(a.peer)/\(a.id)/\(name)"
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        Task {
            defer { c.cancel() }
            guard let head = await StreamProxy.head(c) else { return }
            let lines = head.components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            guard first.count >= 2, first[0] == "GET" || first[0] == "HEAD" else { return await StreamProxy.reply(c, "405 Method Not Allowed") }
            let parts = first[1].split(separator: "/").map(String.init)
            guard parts.count >= 3, parts[0] == token else { return await StreamProxy.reply(c, "403 Forbidden") }
            var start: Int64 = 0, last: Int64?, ranged = false
            for l in lines.dropFirst() where l.lowercased().hasPrefix("range:") {
                let v = l.dropFirst(6).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "bytes=", with: "")
                let ab = v.split(separator: "-", omittingEmptySubsequences: false)
                if let a = ab.first.flatMap({ Int64($0) }) { start = a; ranged = true }
                if ab.count > 1, let b = Int64(ab[1]) { last = b }
            }
            guard let peer = await MainActor.run(body: { Devices.shared.peers.first { $0.id == parts[1] } }),
                  let ch = try? await Devices.shared.open(peer, Msg(t: "read", id: parts[2], offset: start)) else {
                return await StreamProxy.reply(c, "502 Bad Gateway")
            }
            defer { ch.close() }
            guard let f = try? await ch.expect(), f.t == "file", let size = f.size else { return await StreamProxy.reply(c, "404 Not Found") }
            guard start < size || size == 0 else { return await StreamProxy.reply(c, "416 Range Not Satisfiable", ["Content-Range: bytes */\(size)"]) }
            let end = min(last ?? size - 1, size - 1)
            var left = max(0, end - start + 1)
            await StreamProxy.reply(c, ranged ? "206 Partial Content" : "200 OK",
                                    ["Content-Type: application/octet-stream", "Accept-Ranges: bytes", "Content-Length: \(left)"]
                                        + (ranged ? ["Content-Range: bytes \(start)-\(end)/\(size)"] : []))
            guard first[0] == "GET" else { return }
            while left > 0 {
                guard case .data(let d)? = try? await ch.receive(), !d.isEmpty else { return }
                let part = d.prefix(Int(min(Int64(d.count), left)))
                guard await StreamProxy.send(c, Data(part)) else { return }      // mpv went elsewhere (a seek, or it closed)
                left -= Int64(part.count)
            }
        }
    }

    private static func head(_ c: NWConnection) async -> String? {
        var buf = Data()
        while buf.count < 16_384 {
            let more: Data? = await withCheckedContinuation { cont in
                c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, _, _ in cont.resume(returning: d) }
            }
            guard let more, !more.isEmpty else { return nil }
            buf.append(more)
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) { return String(data: buf[..<r.lowerBound], encoding: .utf8) }
        }
        return nil
    }

    private static func send(_ c: NWConnection, _ d: Data) async -> Bool {
        await withCheckedContinuation { cont in c.send(content: d, completion: .contentProcessed { e in cont.resume(returning: e == nil) }) }
    }

    private static func reply(_ c: NWConnection, _ status: String, _ headers: [String] = ["Content-Length: 0"]) async {
        _ = await send(c, Data(("HTTP/1.1 \(status)\r\n" + (headers + ["Connection: close"]).joined(separator: "\r\n") + "\r\n\r\n").utf8))
    }
}
