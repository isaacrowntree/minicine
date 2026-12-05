import AppKit
import Foundation

/// Line-delimited JSON over mpv's IPC socket (IINA passes `--mpv-input-ipc-server` through to its mpv core).
final class MPVSocket {
    private var handle: FileHandle?
    private var buffer = Data()
    private var nextID = 0
    private var replies: [Int: ([String: Any]) -> Void] = [:]
    var onEvent: (([String: Any]) -> Void)?
    var onClose: (() -> Void)?

    static func connect(path: String) -> MPVSocket? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(fd); return nil }
        let s = MPVSocket()
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        s.handle = h
        h.readabilityHandler = { [weak s] fh in
            let d = fh.availableData
            DispatchQueue.main.async {
                guard let s else { return }
                if d.isEmpty { s.shutdown() } else { s.receive(d) }
            }
        }
        return s
    }

    func send(_ command: [Any], reply: (([String: Any]) -> Void)? = nil) {
        guard let handle else { return }
        nextID += 1
        if let reply { replies[nextID] = reply }
        guard var d = try? JSONSerialization.data(withJSONObject: ["command": command, "request_id": nextID]) else { return }
        d.append(0x0A)
        do { try handle.write(contentsOf: d) } catch { shutdown() }
    }

    private func receive(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if let id = j["request_id"] as? Int, id != 0, let r = replies.removeValue(forKey: id) { r(j) }
            else if j["event"] != nil { onEvent?(j) }
        }
    }

    func shutdown() {
        guard let h = handle else { return }
        h.readabilityHandler = nil
        handle = nil
        try? h.close()
        onClose?()
    }
}

/// Drives IINA as an external player: one reused window, live position, watched marking, auto-play of the next episode.
@MainActor @Observable
final class Player {
    private(set) var current: Item?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var paused = false
    var isActive: Bool { current != nil }

    @ObservationIgnored weak var lib: Library?
    @ObservationIgnored private var socket: MPVSocket?
    @ObservationIgnored private var pid: pid_t?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var finishedID: String?
    @ObservationIgnored private var seekToStart = false
    @ObservationIgnored private var launching = false
    @ObservationIgnored private var ignoreTrackEventsUntil = Date.distantPast
    @ObservationIgnored private(set) var aid: Int?
    @ObservationIgnored private(set) var sid: Int?
    private let sockPath = Paths.data.appending(path: "mpv.sock").path

    /// MINICINE_PLAYER_ARGS (integration tests): replaces full screen with these player flags, e.g. muted and windowed.
    static let testArgs = ProcessInfo.processInfo.environment["MINICINE_PLAYER_ARGS"].map { $0.split(separator: " ").map(String.init) }

    static var autoplayNext: Bool {
        UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true
    }

    // MARK: Playing

    func play(_ item: Item, fromStart: Bool) async {
        if let s = socket {
            s.send(["write-watch-later-config"])          // keep the outgoing file's resume point
            seekToStart = fromStart
            s.send(["loadfile", item.url.path, "replace"])
            bringPlayerForward()
            return
        }
        guard !launching else { return }
        // IINA if it's installed; otherwise plain mpv, driven the same way (as on Windows and Linux).
        let exe: String, args: [String]
        if FileManager.default.isExecutableFile(atPath: Paths.iinaCLI) {
            exe = Paths.iinaCLI
            args = ["--no-stdin"] + (Player.testArgs ?? ["--mpv-fs=yes"]) + ["--mpv-input-ipc-server=\(sockPath)", item.url.path]
        } else if let mpv = Shell.tool("mpv") {
            exe = mpv
            args = (Player.testArgs ?? ["--fs", "--force-window=immediate"]) + ["--keep-open=yes", "--input-ipc-server=\(sockPath)",
                    "--save-position-on-quit=yes", "--watch-later-directory=\(Paths.watchLater.path)", item.url.path]
        } else {
            Player.askForPlayer(item)
            return
        }
        launching = true
        defer { launching = false }
        try? FileManager.default.removeItem(atPath: sockPath)
        seekToStart = fromStart
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(250))
            if FileManager.default.fileExists(atPath: sockPath), attach() {
                // The first file usually finishes loading before the socket connects, so its `file-loaded`
                // event is missed: apply its tracks (and a from-start seek) now. Mirrors core/Minicine.Core/Player.cs.
                socket?.send(["get_property", "path"]) { [weak self] r in
                    guard let self, let path = r["data"] as? String, let item = lib?.item(atPath: path), let lib else { return }
                    current = item
                    if seekToStart { socket?.send(["seek", 0, "absolute"]); seekToStart = false }
                    applyTracks(lib.trackChoice(item), for: item)
                }
                return
            }
        }
    }

    /// After Minicine restarts, pick up a player it launched earlier (if it's still open).
    func reattach() {
        guard socket == nil, FileManager.default.fileExists(atPath: sockPath) else { return }
        if !attach() { try? FileManager.default.removeItem(atPath: sockPath) }
        else { socket?.send(["get_property", "path"]) { [weak self] r in
            if let path = r["data"] as? String, let item = self?.lib?.item(atPath: path) { self?.current = item }
        } }
    }

    /// Neither IINA nor mpv: say what's needed instead of handing an MKV to QuickTime.
    static func askForPlayer(_ item: Item) {
        let a = NSAlert()
        a.messageText = "Minicine needs a video player"
        a.informativeText = "Install IINA (recommended) or mpv to play videos with Minicine's audio and subtitle choices, progress and next-episode playback. With Homebrew: brew install --cask iina"
        a.addButton(withTitle: "Get IINA")
        a.addButton(withTitle: "Open in Default App")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(URL(string: "https://iina.io")!)
        case .alertSecondButtonReturn: NSWorkspace.shared.open(item.url)
        default: break
        }
    }

    func togglePause() { socket?.send(["cycle", "pause"]) }
    func seek(by s: Double) { socket?.send(["seek", s, "relative"]) }
    func seek(to s: Double) { socket?.send(["seek", s, "absolute"]); position = s }
    func stop() { socket?.send(["quit-watch-later"]) }

    func bringPlayerForward() {
        guard let pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    // MARK: Connection

    private func attach() -> Bool {
        guard let s = MPVSocket.connect(path: sockPath) else { return false }
        socket = s
        s.onEvent = { [weak self] in self?.handle($0) }
        s.onClose = { [weak self] in self?.detached() }
        for (i, prop) in ["path", "pause", "duration", "eof-reached", "aid", "sid"].enumerated() { s.send(["observe_property", i + 1, prop]) }
        s.send(["get_property", "pid"]) { [weak self] r in self?.pid = (r["data"] as? Int).map { pid_t($0) } }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        return true
    }

    private func poll() {
        socket?.send(["get_property", "time-pos"]) { [weak self] r in
            guard let self, let t = r["data"] as? Double, let cur = current else { return }
            position = t
            lib?.setLiveResume(cur.id, t)
            if duration > 0, t / duration >= 0.92, !(lib?.isWatched(cur.id) ?? true) { lib?.setWatched([cur], true) }
        }
    }

    private func handle(_ e: [String: Any]) {
        switch e["event"] as? String {
        case "property-change":
            switch e["name"] as? String {
            case "path":
                guard let path = e["data"] as? String else { return }
                current = lib?.item(atPath: path)
                ignoreTrackEventsUntil = Date().addingTimeInterval(4)
                finishedID = nil
                position = 0
                if let c = current { lib?.markPlayed(c) }
            case "pause": paused = e["data"] as? Bool ?? false
            case "duration": duration = e["data"] as? Double ?? 0
            case "eof-reached": if e["data"] as? Bool == true { finished() }
            case "aid", "sid":
                let v = e["data"] as? Int   // false/"no" = off
                if e["name"] as? String == "aid" { aid = v } else { sid = v }
                // A change you make in IINA after the file has settled becomes the rule for this pattern.
                if Date() > ignoreTrackEventsUntil, let cur = current { lib?.learnTracks(cur, aid: aid, sid: sid) }
            default: break
            }
        case "file-loaded":
            if seekToStart { socket?.send(["seek", 0, "absolute"]); seekToStart = false }
            ignoreTrackEventsUntil = Date().addingTimeInterval(4)
            socket?.send(["get_property", "path"]) { [weak self] r in
                guard let self, let path = r["data"] as? String, let item = lib?.item(atPath: path), let lib else { return }
                current = item
                applyTracks(lib.trackChoice(item), for: item)
            }
        case "end-file":
            if e["reason"] as? String == "eof" { finished() }
        default: break
        }
    }

    /// Re-applies the chosen tracks to whatever IINA is playing (also used when you change them in Minicine mid-episode).
    /// Sets both tracks explicitly, exactly as the title's page shows them, so the player's own automatic
    /// choice (IINA's differs from mpv's) or the previous video's tracks never decide.
    func applyTracks(_ c: TrackChoice, for item: Item) {
        ignoreTrackEventsUntil = Date().addingTimeInterval(3)
        let r = c.resolved(for: item)
        socket?.send(["set_property", "aid", r.audio.map { $0.n as Any } ?? "auto"])
        socket?.send(["set_property", "sid", r.sub.map { $0.n as Any } ?? "no"])
    }

    private func finished() {
        guard let cur = current, finishedID != cur.id else { return }
        finishedID = cur.id
        lib?.setWatched([cur], true)
        if Player.autoplayNext, cur.kind == .episode, let next = lib?.episode(after: cur) {
            lib?.showToast("Up next: \(next.title) \(next.epLabel)", item: next)
            Task { await play(next, fromStart: false) }
        }
    }

    private func detached() {
        timer?.invalidate()
        timer = nil
        socket = nil
        let wasPlaying = current != nil
        current = nil
        pid = nil
        try? FileManager.default.removeItem(atPath: sockPath)
        guard wasPlaying else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(700))   // let IINA write the resume point
            lib?.refreshResume()
            // Come back to the library when the player closes.
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg)
        }
    }
}
