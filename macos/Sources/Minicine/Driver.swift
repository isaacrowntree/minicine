import AppKit
import Foundation

/// `Minicine --driver`: the integration-test driver. Reads one JSON command per line on stdin and answers each with one
/// JSON line on stdout. The same protocol is spoken by `minicine-cli --driver` (Windows/Linux, core/Minicine.Cli/Driver.cs), so
/// tests/integration/ is written once for all three. Never opens Minicine's window. Run with MINICINE_DATA (a scratch data
/// folder: its own player socket, state and settings) and MINICINE_DIRS (the folders to scan); see tests/integration/PROTOCOL.md.
@MainActor enum Driver {
    static var toasts: [String] = []

    static func runIfAsked() {
        guard CommandLine.arguments.contains("--driver") else { return }
        guard ProcessInfo.processInfo.environment["MINICINE_DATA"] != nil else {
            FileHandle.standardError.write(Data("--driver needs MINICINE_DATA (a scratch folder), so it never touches your real library or player\n".utf8))
            exit(2)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        setvbuf(stdout, nil, _IOLBF, 0)
        let lib = Shared.library
        lib.onToast = { toasts.append($0) }
        Thread.detachNewThread {
            while let line = readLine() {
                guard let d = line.data(using: .utf8), let req = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                let sem = DispatchSemaphore(value: 0)
                let box = Box()
                Task { @MainActor in
                    box.reply = await handle(req, lib)
                    sem.signal()
                }
                sem.wait()
                var out = box.reply
                if let id = req["id"] { out["id"] = id }
                if let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) {
                    FileHandle.standardOutput.write(data + Data("\n".utf8))
                }
                if req["cmd"] as? String == "quit" { Task { @MainActor in Casting.shared.stopForQuit(); exit(0) } }
            }
            Task { @MainActor in Casting.shared.stopForQuit(); exit(0) }
        }
        RunLoop.main.run()
    }

    final class Box: @unchecked Sendable { var reply: [String: Any] = [:] }

    static func wait(_ seconds: Double, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }

    static func handle(_ r: [String: Any], _ lib: Library) async -> [String: Any] {
        let c = Casting.shared
        let p = lib.player
        func item() -> Item? { (r["path"] as? String).flatMap { lib.item(atPath: $0) } }
        func itemJSON(_ i: Item) -> [String: Any] {
            let t = lib.trackChoice(i).resolved(for: i)
            return ["path": i.url.path, "title": i.title, "kind": "\(i.kind)", "resume": i.resume, "watched": lib.isWatched(i.id),
                    "played": i.lastPlayed != nil, "audio": t.audio?.n ?? NSNull(), "sub": t.sub?.n ?? NSNull()]
        }
        switch r["cmd"] as? String {
        case "hello":
            return ["ok": true, "platform": "macos",
                    "player": FileManager.default.isExecutableFile(atPath: Paths.iinaCLI) ? "iina" : "mpv",
                    "go2tv": Casting.go2tv ?? NSNull()]
        case "library":
            await wait(120) { lib.loaded }
            return ["ok": lib.loaded, "items": lib.items.sorted { $0.url.path < $1.url.path }.map(itemJSON)]
        case "item":
            guard let i = item() else { return ["ok": false, "error": "no such item"] }
            return ["ok": true, "item": itemJSON(i)]
        case "set-resume":
            // Writes the player's resume file for a path (as the player would when you stop part-way).
            guard let path = r["path"] as? String, let t = r["seconds"] as? Double else { return ["ok": false] }
            let f = Paths.watchLater.appending(path: md5(path).uppercased())
            try? FileManager.default.createDirectory(at: Paths.watchLater, withIntermediateDirectories: true)
            try? "start=\(t)\n".write(to: f, atomically: true, encoding: .utf8)
            lib.refreshResume()
            await wait(3) { lib.item(atPath: path)?.resume == t }
            return ["ok": lib.item(atPath: path)?.resume == t]
        case "play":
            guard let i = item() else { return ["ok": false, "error": "no such item"] }
            await p.play(i, fromStart: r["fromStart"] as? Bool ?? false)
            return ["ok": true]
        case "player":
            return ["ok": true, "active": p.isActive, "path": p.current?.url.path ?? NSNull(), "position": p.position,
                    "duration": p.duration, "paused": p.paused, "aid": p.aid ?? NSNull(), "sid": p.sid ?? NSNull()]
        case "player-pause": p.togglePause(); return ["ok": true]
        case "player-seek": p.seek(to: r["to"] as? Double ?? 0); return ["ok": true]
        case "player-stop": p.stop(); return ["ok": true]
        case "tvs":
            if let a = r["addresses"] as? [String] { c.addresses = a } else { c.search(force: true) }
            try? await Task.sleep(for: .milliseconds(200))
            await wait(15) { !c.searching }
            return ["ok": true, "tvs": c.devices.map { ["name": $0.name, "location": $0.location, "control": ($0.control as Any?) ?? NSNull()] as [String: Any] }]
        case "cast":
            guard let i = item(), let tv = c.devices.first(where: { $0.location == r["tv"] as? String }) else { return ["ok": false, "error": "no such item or TV"] }
            c.cast(i, to: tv, lib: lib)
            return ["ok": true]
        case "cast-status":
            let s = c.current
            return ["ok": true, "active": s != nil,
                    "phase": s.map { ["preparing", "waiting", "started"][[.preparing, .waiting, .started].firstIndex(of: $0.phase)!] } ?? NSNull(),
                    "state": c.status?.state ?? NSNull(), "transportStatus": c.status?.transportStatus ?? NSNull(),
                    "position": c.status?.position ?? 0, "duration": c.status?.duration ?? 0,
                    "note": s?.note ?? NSNull(), "transcoding": s?.transcoding ?? false, "line": c.statusLine()]
        case "cast-pause": c.togglePause(); return ["ok": true]
        case "cast-skip": c.skip(forward: r["forward"] as? Bool ?? true); return ["ok": true]
        case "cast-stop": c.stop(); return ["ok": true]
        case "toasts": return ["ok": true, "toasts": toasts]
        case "api":
            ApiServer.shared.enabled = r["on"] as? Bool ?? true
            return ["ok": true, "running": ApiServer.shared.running, "endpoint": ApiServer.endpoint, "error": ApiServer.shared.error as Any? ?? NSNull()]
        case "devices":
            let d = Devices.shared
            return ["ok": true, "device": d.id, "awake": Awake.active, "code": d.pairingCode ?? NSNull(), "port": d.port.map { Int($0) } ?? NSNull(),
                    "peers": d.peers.map { ["id": $0.id, "name": $0.name, "nearby": d.isNearby($0)] as [String: Any] },
                    "jobs": d.jobs.map { j in
                        ["title": j.title, "incoming": j.incoming, "move": j.move, "done": j.done, "total": j.total, "line": j.summary,
                         "state": j.state == .running ? "running" : j.state == .finished ? "finished" : "failed"] as [String: Any] }]
        case "pair-start": return ["ok": true, "code": Devices.shared.startPairing()]
        case "pair-join":
            do { let p = try await Devices.shared.join(code: r["code"] as? String ?? ""); return ["ok": true, "peer": p.id] }
            catch { return ["ok": false, "error": error.localizedDescription] }
        case "device-library":
            guard let peer = Devices.shared.peers.first(where: { $0.id == r["peer"] as? String }) else { return ["ok": false, "error": "no such device"] }
            do {
                let titles = try await Devices.shared.library(of: peer)
                return ["ok": true, "free": Devices.shared.free[peer.id] ?? NSNull(),
                        "titles": titles.map { ["title": $0.title, "type": $0.type, "size": $0.size, "ids": $0.ids] as [String: Any] }]
            } catch { return ["ok": false, "error": error.localizedDescription] }
        case "send", "fetch":
            guard let peer = Devices.shared.peers.first(where: { $0.id == r["peer"] as? String }) else { return ["ok": false, "error": "no such device"] }
            let move = r["move"] as? Bool ?? false
            if r["cmd"] as? String == "send" {
                let list = (r["paths"] as? [String] ?? []).compactMap { lib.item(atPath: $0) }
                guard !list.isEmpty else { return ["ok": false, "error": "no such item"] }
                Devices.shared.send(list, title: list[0].title, to: peer, move: move)
            } else {
                Devices.shared.fetch(r["ids"] as? [String] ?? [], title: r["title"] as? String ?? "Videos", from: peer, move: move)
            }
            return ["ok": true]
        case "quit": return ["ok": true]
        default: return ["ok": false, "error": "unknown command"]
        }
    }
}
