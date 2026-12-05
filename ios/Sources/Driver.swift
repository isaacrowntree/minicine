#if DEBUG
import Foundation
import Network

/// The integration-test driver (debug builds, launched with MINICINE_DRIVER=<port>): the same one-JSON-line-per-request
/// protocol as `Minicine --driver` on the Mac (tests/integration/PROTOCOL.md), over a local TCP port, which the Simulator
/// shares with the Mac. So tests/integration/run.py is written once for every Minicine.
@MainActor enum Driver {
    private static var listener: NWListener?

    static func start(port: UInt16, lib: Library) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { return }
        l.newConnectionHandler = { c in
            c.start(queue: .main)
            Task { @MainActor in read(c, Data(), lib) }
        }
        l.start(queue: .main)
        listener = l
    }

    private static func read(_ c: NWConnection, _ pending: Data, _ lib: Library) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
            Task { @MainActor in
                var buf = pending + (data ?? Data())
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf = Data(buf[buf.index(after: nl)...])
                    guard let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    var out = await handle(req, lib)
                    if let id = req["id"] { out["id"] = id }
                    if let d = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) {
                        c.send(content: d + Data("\n".utf8), completion: .contentProcessed { _ in })
                    }
                }
                if done || error != nil { c.cancel() } else { read(c, buf, lib) }
            }
        }
    }

    private static func wait(_ seconds: Double, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func handle(_ r: [String: Any], _ lib: Library) async -> [String: Any] {
        let p = lib.player
        let d = Devices.shared
        func where_(_ i: Item) -> String { i.url.isFileURL ? i.url.path : i.url.absoluteString }
        func item(_ path: String? = r["path"] as? String) -> Item? { lib.items.first { $0.url.path == path } ?? lib.remote.first { $0.url.absoluteString == path } }
        func json(_ i: Item) -> [String: Any] {
            let t = lib.trackChoice(i).resolved(for: i)
            return ["path": where_(i), "remote": i.away != nil, "size": i.size, "title": i.title, "kind": "\(i.kind)", "resume": i.resume, "watched": i.watched,
                    "played": i.lastPlayed != nil, "audio": t.audio?.n ?? NSNull(), "sub": t.sub?.n ?? NSNull()]
        }
        func peer() -> Peer? { d.peers.first { $0.id == r["peer"] as? String } }
        switch r["cmd"] as? String {
        case "hello": return ["ok": true, "platform": "ios", "player": "mpv", "go2tv": NSNull(), "root": Paths.documents.path]
        case "library":
            await wait(120) { lib.loaded }
            return ["ok": lib.loaded, "items": lib.items.sorted { $0.url.path < $1.url.path }.map(json)]
        case "remote":      // what a nearby paired computer has, as this phone shows it (played from there, not copied)
            await Remote.shared.refreshAll()
            return ["ok": true, "items": lib.remote.sorted { $0.url.absoluteString < $1.url.absoluteString }.map(json)]
        case "item":
            guard let i = item() else { return ["ok": false, "error": "no such item"] }
            return ["ok": true, "item": json(i)]
        case "set-resume":
            guard let i = item(), let t = r["seconds"] as? Double else { return ["ok": false, "error": "no such item"] }
            lib.setResume(i.id, t, final: true)
            return ["ok": true]
        case "play":
            guard let i = item() else { return ["ok": false, "error": "no such item"] }
            lib.play(i, fromStart: r["fromStart"] as? Bool ?? false)
            return ["ok": true]
        case "player":
            return ["ok": true, "active": p.isActive, "path": p.item.map(where_) ?? NSNull(), "position": p.position, "duration": p.duration,
                    "paused": p.paused, "aid": p.aid ?? NSNull(), "sid": p.sid ?? NSNull()]
        case "player-pause": p.togglePause(); return ["ok": true]
        case "player-seek": p.seek(to: r["to"] as? Double ?? 0); return ["ok": true]
        case "player-stop", "quit": p.close(); return ["ok": true]
        case "show":        // which screen is up: `tab` (0 library, 1 devices), `path` (that video's title page), `search`
            let nav = Nav.shared
            nav.tab = r["tab"] as? Int ?? 0
            nav.nudge = (r["nudge"] as? Double).map { CGFloat($0) }
            if let i = item(), let t = lib.titles.first(where: { $0.type == .show ? $0.episodes.contains { $0.id == i.id } : $0.item.id == i.id }) {
                nav.path = [Route(id: t.id, source: r["from"] as? String ?? "Films")]
            } else { nav.path = r["search"] as? Bool == true ? [.search] : [] }
            return ["ok": true]
        case "toasts": return ["ok": true, "toasts": lib.toasts]
        case "devices":
            return ["ok": true, "device": d.id, "code": d.pairingCode ?? NSNull(), "port": d.port.map { Int($0) } ?? NSNull(),
                    "peers": d.peers.map { ["id": $0.id, "name": $0.name, "nearby": d.isNearby($0)] as [String: Any] },
                    "jobs": d.jobs.map { j in
                        ["title": j.title, "incoming": j.incoming, "move": j.move, "done": j.done, "total": j.total, "line": j.summary,
                         "state": j.state == .running ? "running" : j.state == .finished ? "finished" : "failed"] as [String: Any] }]
        case "pair-start": return ["ok": true, "code": d.startPairing()]
        case "pair-join":
            do { let p = try await d.join(code: r["code"] as? String ?? ""); return ["ok": true, "peer": p.id] }
            catch { return ["ok": false, "error": error.localizedDescription] }
        case "device-library":
            guard let peer = peer() else { return ["ok": false, "error": "no such device"] }
            do {
                let titles = try await d.library(of: peer)
                return ["ok": true, "free": d.free[peer.id] ?? NSNull(),
                        "titles": titles.map { ["title": $0.title, "type": $0.type, "size": $0.size, "ids": $0.ids] as [String: Any] }]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        case "send":
            guard let peer = peer() else { return ["ok": false, "error": "no such device"] }
            let list = (r["paths"] as? [String] ?? []).compactMap { item($0) }
            guard !list.isEmpty else { return ["ok": false, "error": "no such item"] }
            d.send(list, title: list[0].title, to: peer, move: r["move"] as? Bool ?? false)
            return ["ok": true]
        case "fetch":
            guard let peer = peer() else { return ["ok": false, "error": "no such device"] }
            d.fetch(r["ids"] as? [String] ?? [], title: r["title"] as? String ?? "Videos", from: peer, move: r["move"] as? Bool ?? false)
            return ["ok": true]
        default: return ["ok": false, "error": "unknown command"]
        }
    }
}
#endif
