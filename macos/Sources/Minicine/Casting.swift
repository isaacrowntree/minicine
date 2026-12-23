import AppKit
import Darwin
import Foundation

/// A TV (UPnP/DLNA media renderer) found on the network or added by address.
struct TVDevice: Identifiable, Hashable, Sendable {
    let name: String
    let location: String      // device description URL, what go2tv's -t takes
    var control: String? = nil  // its AVTransport control URL, for asking what it's doing
    var udn: String? = nil      // unique device id (one TV can answer on several addresses)
    var id: String { location }
}

/// What the TV says it's doing (UPnP AVTransport).
struct TVStatus: Equatable, Sendable {
    var state: String         // PLAYING, PAUSED_PLAYBACK, TRANSITIONING, STOPPED, NO_MEDIA_PRESENT
    var transportStatus: String // OK or ERROR_OCCURRED
    var position: Double      // seconds
    var duration: Double
}

/// Your place in what the TV is playing: gets the TV to the saved place, then keeps the saved place up to date.
/// Until the TV is there nothing is saved, or its first minutes would replace the place you want.
/// Mirrors CastPlace in core/Minicine.Core/Casting.cs.
struct CastPlace {
    static let attempts = 5
    private let target: Double
    private var pending: Bool
    private var tries = 0, wait = 0
    private var saved: Double
    /// Below this nothing is saved: the TV started from the beginning although there was a place to go to.
    private var floor: Double

    init(resume: Double, duration: Double, canSeek: Bool) {
        let wanted = resume > 5 && (duration == 0 || resume < duration * 0.92)
        target = resume
        saved = resume
        pending = wanted && canSeek
        floor = wanted && !canSeek ? 60 : 1
    }

    enum Step: Equatable { case nothing, seek(Double), save(Double), gaveUp(Double) }

    /// What to do about the TV's latest answer (every 2 s).
    mutating func step(_ state: String, _ position: Double) -> Step {
        guard state == "PLAYING" || state == "PAUSED_PLAYBACK" else { return .nothing }
        if pending {
            // Seeks land on a keyframe, so a little early is there.
            if tries > 0, position >= target - min(15, target / 4) { pending = false }
            else if state != "PLAYING" { return .nothing }          // LG refuses to seek while paused
            else if wait > 0 { wait -= 1; return .nothing }         // accepted: give it time to load
            else if tries >= CastPlace.attempts { pending = false; floor = 60; return .gaveUp(target) }
            else { tries += 1; wait = 2; return .seek(target) }
        }
        guard position > floor, abs(position - saved) >= 5 else { return .nothing }
        saved = position
        return .save(position)
    }

    /// The TV said no: ask again next time instead of waiting for it.
    mutating func refused() { wait = 0 }
}

/// "Play on TV" through go2tv (https://github.com/alexballas/go2tv), run like IINA: Minicine finds the TVs, picks the
/// tracks, and hands the file to go2tv, which serves it to the TV over DLNA. Minicine asks the TV itself (UPnP
/// AVTransport) what it's doing, so the bar shows real progress, and a cast that never starts says why.
@MainActor @Observable
final class Casting {
    static let shared = Casting()

    /// One cast, from the click until it ends.
    struct Session {
        let id: UUID
        let item: Item
        let tv: TVDevice
        let title: String
        var note: String?
        var phase: Phase = .preparing
        var preparing = "Getting ready…"
        var transcoding = false   // -a: go2tv re-streams through ffmpeg (no byte seeking, so no resume)
        enum Phase: Equatable { case preparing, waiting, started }
    }

    private(set) var devices: [TVDevice] = []
    private(set) var searching = false
    private(set) var current: Session?
    /// Nil until the TV answers.
    private(set) var status: TVStatus?
    /// When the TV was asked to play; drives "still waiting" advice.
    private(set) var askedAt: Date?
    @ObservationIgnored private var process: PTYProcess?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var lastSearch = Date.distantPast

    /// Kept for the bar and the test: (title, TV name, note).
    var active: (title: String, tv: String, note: String?)? { current.map { ($0.title, $0.tv.name, $0.note) } }
    var started: Bool { current?.phase == .started }

    static let addressesKey = "tvAddresses"
    /// Stored (not read from UserDefaults on each access) so views observing it update when one is added or removed.
    var addresses: [String] = Casting.defaults.stringArray(forKey: Casting.addressesKey) ?? [] {
        didSet { Casting.defaults.set(addresses, forKey: Casting.addressesKey); search(force: true) }
    }
    /// Test runs (MINICINE_DATA set) keep their TV addresses out of the real settings.
    static let defaults = ProcessInfo.processInfo.environment["MINICINE_DATA"] == nil ? UserDefaults.standard : UserDefaults(suiteName: "com.isaacrowntree.minicine.test")!

    static var go2tv: String? {
        ["/Applications/Go2TV.app/Contents/MacOS/go2tv", "\(NSHomeDirectory())/Applications/Go2TV.app/Contents/MacOS/go2tv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? Shell.tool("go2tv")
    }
    static let log = Paths.data.appending(path: "cast/go2tv.log")

    // MARK: Finding TVs

    /// Asks the network for media renderers (multicast), and each added address directly (works with VPNs like WARP).
    func search(force: Bool = false) {
        guard !searching, force || Date().timeIntervalSince(lastSearch) > 20 else { return }
        searching = true
        lastSearch = Date()
        let manual = addresses
        Task.detached(priority: .utility) {
            var locations = Set(SSDP.search(unicast: manual.filter { !$0.hasPrefix("http") }))
            for m in manual where m.hasPrefix("http") { locations.insert(m) }
            // A TV can answer on several interfaces with the same description; keep one per device.
            var found: [String: TVDevice] = [:]
            await withTaskGroup(of: TVDevice?.self) { g in
                for loc in locations { g.addTask { await SSDP.describe(loc) } }
                for await d in g { if let d, found[d.udn ?? d.location] == nil { found[d.udn ?? d.location] = d } }
            }
            let sorted = found.values.sorted { $0.name < $1.name }
            await MainActor.run {
                self.devices = sorted
                self.searching = false
            }
        }
    }

    // MARK: Playing

    func cast(_ item: Item, to tv: TVDevice, lib: Library) {
        guard let exe = Casting.go2tv else { Casting.askForGo2TV(); return }
        guard FileManager.default.fileExists(atPath: item.url.path) else { lib.showToast("That file is no longer there"); return }
        let previous = process
        stop()
        let id = UUID()
        current = Session(id: id, item: item, tv: tv, title: item.kind == .episode ? "\(item.title) \(item.epLabel)" : item.title)
        keepAwake(true)
        let r = lib.trackChoice(item).resolved(for: item)
        let defaultAudio = item.audioTracks.first(where: \.isDefault) ?? item.audioTracks.first
        Task {
            // go2tv serves on a fixed port: the last one must be gone before the next starts.
            await previous?.waitUntilExit(timeout: 4)
            // Subtitles go to the TV as a file (plain text). TVs play a file's default audio track, so when another one
            // is chosen (Japanese, say) Minicine casts a clone of the file with that track made the default: no extra disk
            // space, the picture untouched (HDR too), seeking, resume and subtitles all work. If no clone can be made,
            // go2tv re-streams that audio through ffmpeg when no subtitles are needed (no seeking then); otherwise the
            // default audio plays and the bar says which track to pick with the TV's remote.
            var subFile: URL?
            if let sub = r.sub {
                current?.preparing = "Getting subtitles ready…"
                subFile = await Casting.extractSubtitles(item, sub)
            }
            var video = item.url
            var note: String?
            var transcoding = false
            if let a = r.audio, a.n != defaultAudio?.n {
                guard current?.id == id else { return }
                current?.preparing = "Getting \(a.language) audio ready…"
                if let clone = await Casting.withAudioDefault(item, a) {
                    video = clone
                } else if subFile == nil, Shell.tool("ffmpeg") != nil {
                    transcoding = true
                } else {
                    note = "Choose \(a.language) audio with your TV remote (audio track \(a.n))."
                }
            }
            guard current?.id == id else { return }   // stopped, or another cast began, while preparing
            var args = ["-v", video.path, "-t", tv.location]
            if let subFile { args += ["-s", subFile.path] }
            if transcoding, let a = r.audio, let ff = Shell.tool("ffmpeg") { args += ["-a", String(a.n), "-ffmpeg", ff] }
            if r.sub != nil && subFile == nil { note = "These subtitles are pictures; turn them on with your TV remote." }
            let launched = Date()
            var p: PTYProcess?
            p = PTYProcess(exe, args, log: Casting.log, onExit: { [weak self] in
                Task { @MainActor in
                    guard let self, self.current?.id == id else { return }
                    let quick = Date().timeIntervalSince(launched) < 10 && !self.started
                    self.finish()
                    // go2tv ending before the TV played means it couldn't reach the TV or the TV refused.
                    if quick { lib.showToast("\(tv.name) didn’t start playing. \(Casting.lastError(Casting.log) ?? "")") }
                }
            })
            guard let p else { finish(); lib.showToast("Couldn’t start go2tv"); return }
            process = p
            current?.note = note
            current?.transcoding = transcoding
            current?.phase = .waiting
            askedAt = Date()
            lib.markPlayed(item)
            watch(id, lib: lib)
        }
    }

    /// Stops what's playing on the TV and closes go2tv.
    func stop() {
        process?.stop()
        finish()
    }

    /// Quitting Minicine: go2tv is its child and would be cut off mid-stream; ask it to stop the TV first.
    func stopForQuit() {
        process?.stopNow()
        finish()
    }

    private func finish() {
        Casting.removeClones()
        process = nil
        watcher?.cancel(); watcher = nil
        current = nil; status = nil; askedAt = nil
        keepAwake(false)
    }

    /// Pause / play, and 10 s back / 30 s forward, through go2tv's own keys (it handles seeking a transcoded stream).
    func togglePause() { process?.send("p") }
    func skip(forward: Bool) { process?.send(forward ? "\u{1b}[C" : "\u{1b}[D") }

    /// The Mac must not sleep mid-film: it is the server the TV is reading from.
    private func keepAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
                                                          reason: "Playing a video on a TV")
        } else if !on, let a = awake {
            ProcessInfo.processInfo.endActivity(a); awake = nil
        }
    }

    /// Asks the TV every 2 s what it's doing. Once it plays: resumes at your saved place (direct play only) and keeps that
    /// place up to date (`CastPlace`), marks the item watched past 92%, and ends the cast when the TV stops (end of the video, or Stop on its remote).
    private func watch(_ id: UUID, lib: Library) {
        guard let s = current, let control = s.tv.control else { return }
        watcher = Task { [weak self] in
            var stoppedPolls = 0, failedPolls = 0
            var place: CastPlace?, markedWatched = false
            var lastPosition = 0.0, lastDuration = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.current?.id == id else { return }
                guard let st = await SSDP.status(control) else {
                    failedPolls += 1
                    // The TV stopped answering (turned off, left the network) for a good while: end the cast.
                    if failedPolls >= 15, self.started { self.stop(); lib.showToast("Lost touch with \(s.tv.name)") ; return }
                    continue
                }
                failedPolls = 0
                guard !Task.isCancelled, self.current?.id == id else { return }
                self.status = st
                if st.state == "PLAYING", self.current?.phase != .started {
                    self.current?.phase = .started
                    place = CastPlace(resume: s.item.resume, duration: st.duration, canSeek: !s.transcoding)
                }
                if st.state == "PLAYING", st.duration > 0 { lastPosition = st.position; lastDuration = st.duration }
                if !markedWatched, st.duration > 0, st.position / st.duration >= 0.92 {
                    markedWatched = true
                    lib.setWatched([s.item], true)
                    lib.savePlace(s.item, 0)
                }
                if !markedWatched, let step = place?.step(st.state, st.position) {
                    switch step {
                    case .nothing: break
                    case .save(let t): lib.savePlace(s.item, t)
                    case .gaveUp(let t): lib.showToast("\(s.tv.name) wouldn’t skip to \(clock(t)). Use its remote.")
                    case .seek(let t):
                        if await !SSDP.seek(control, to: t) { place?.refused() }
                        guard !Task.isCancelled, self.current?.id == id else { return }
                    }
                }
                if st.transportStatus == "ERROR_OCCURRED", !self.started {
                    self.stop(); lib.showToast("\(s.tv.name) couldn’t play this file"); return
                }
                if self.started, ["STOPPED", "NO_MEDIA_PRESENT"].contains(st.state) {
                    stoppedPolls += 1
                    if stoppedPolls >= 2 {
                        // Polls are 2 s apart, so the end can fall between them: stopping in the last moments counts.
                        if !markedWatched, lastDuration > 0, lastPosition >= lastDuration * 0.92 || lastDuration - lastPosition <= 5 {
                            lib.setWatched([s.item], true)
                            lib.savePlace(s.item, 0)
                        }
                        self.stop(); return
                    }
                } else { stoppedPolls = 0 }
            }
        }
    }

    /// The last readable line go2tv printed (its screen is full of terminal escapes).
    static func lastError(_ log: URL) -> String? {
        guard let d = try? Data(contentsOf: log), let s = String(data: d, encoding: .utf8) else { return nil }
        let clean = s.replacingOccurrences(of: "\u{1b}(\\[[0-9;?>]*[A-Za-z]|\\][^\u{7}\u{1b}]*(\u{7}|\u{1b}\\\\)|[()][A-Z0-9])", with: "", options: .regularExpression)
        if let e = clean.range(of: "Encountered error(s): ") { return clean[e.upperBound...].split(whereSeparator: \.isNewline).first.map(String.init) }
        return nil
    }

    /// The video with `audio` as its default audio track, for TVs that play the default (LG does): an instant APFS
    /// clone on the film's own disk (no extra space: it shares the film's data) with only the default-audio flags
    /// changed by mkvpropedit, a few KB. MKV only. Nil if it can't be done (other formats or file systems, no
    /// mkvpropedit), and the caller falls back. Removed when the cast ends (`removeClones`).
    static func withAudioDefault(_ item: Item, _ audio: Track) async -> URL? {
        guard item.url.pathExtension.lowercased() == "mkv", let edit = Shell.tool("mkvpropedit"),
              let tmp = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: item.url, create: true)
        else { return nil }
        // Its own folder and the film's file name, because the TV shows the file name as the title.
        let out = tmp.appending(path: item.url.lastPathComponent)
        guard clonefile(item.url.path, out.path, 0) == 0 else { try? FileManager.default.removeItem(at: tmp); return nil }
        clones.append(tmp)
        var args = [out.path]
        for t in item.audioTracks { args += ["--edit", "track:a\(t.n)", "--set", "flag-default=\(t.n == audio.n ? 1 : 0)"] }
        let (_, code) = await Shell.run(edit, args, timeout: 60)
        guard code == 0 || code == 1 else { removeClones(); return nil }   // 1 = finished with warnings
        return out
    }

    /// Clones made for casts (each in its own temporary folder on the film's disk).
    static var clones: [URL] = []
    static func removeClones() {
        for c in clones { try? FileManager.default.removeItem(at: c) }
        clones = []
    }

    /// Text subtitle track → .srt next to Minicine's data, for go2tv's -s. Picture subtitles (PGS, DVD) can't be converted.
    /// Kept between casts (keyed by file and track), since reading a whole file for its subtitles takes a while.
    /// `-c:s text` writes the words only: TVs show styling markup (ASS → <font …> tags) as text.
    static func extractSubtitles(_ item: Item, _ sub: Track) async -> URL? {
        guard ["subrip", "ass", "ssa", "mov_text", "webvtt", "text"].contains(sub.codec), let ff = Shell.tool("ffmpeg") else { return nil }
        let dir = Paths.data.appending(path: "cast")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appending(path: "\(item.id)-\(item.size)-s\(sub.n)-plain.srt")
        if let a = try? FileManager.default.attributesOfItem(atPath: out.path), (a[.size] as? Int ?? 0) > 0 { return out }
        let tmp = dir.appending(path: "\(UUID().uuidString).srt")
        await Shell.run(ff, ["-v", "error", "-y", "-i", item.url.path, "-map", "0:s:\(sub.n - 1)", "-c:s", "text", tmp.path], timeout: 180)
        guard let a = try? FileManager.default.attributesOfItem(atPath: tmp.path), (a[.size] as? Int ?? 0) > 0 else {
            try? FileManager.default.removeItem(at: tmp); return nil
        }
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.moveItem(at: tmp, to: out)
        return out
    }

    static func askForGo2TV() {
        let a = NSAlert()
        a.messageText = "Play on TV needs go2tv"
        a.informativeText = "go2tv is a free app that sends videos to smart TVs. Install it with Homebrew (brew install --cask go2tv) or from its website, then try again."
        a.addButton(withTitle: "Get go2tv")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "https://github.com/alexballas/go2tv/releases/latest")!) }
    }
}

// MARK: - SSDP

enum SSDP {
    private static let query = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"

    /// Device description URLs from renderers that answer (multicast, plus each host asked directly).
    static func search(unicast hosts: [String], timeout: Double = 3) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        func send(to host: String, port: UInt16 = 1900) {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return }
            _ = query.withCString { p in
                withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, p, strlen(p), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            }
        }
        for _ in 0..<2 {
            send(to: "239.255.255.250")
            for h in hosts {
                let parts = h.split(separator: ":")
                send(to: String(parts[0]), port: parts.count > 1 ? UInt16(parts[1]) ?? 1900 : 1900)
            }
        }
        var found = Set<String>()
        var buf = [UInt8](repeating: 0, count: 4096)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0, let s = String(bytes: buf[0..<n], encoding: .utf8) else { continue }
            for line in s.split(separator: "\r\n") where line.lowercased().hasPrefix("location:") {
                found.insert(line.dropFirst(9).trimmingCharacters(in: .whitespaces))
            }
        }
        return Array(found)
    }

    /// Reads a device description: its name, and whether it's a media renderer at all.
    static func describe(_ location: String) async -> TVDevice? {
        guard let url = URL(string: location),
              let (d, _) = try? await URLSession.shared.data(from: url),
              let x = String(data: d, encoding: .utf8), x.contains("MediaRenderer") else { return nil }
        func tag(_ t: String) -> String? {
            guard let a = x.range(of: "<\(t)>"), let b = x.range(of: "</\(t)>", range: a.upperBound..<x.endIndex) else { return nil }
            return String(x[a.upperBound..<b.lowerBound])
        }
        // The AVTransport service's controlURL (relative to the description URL, or URLBase when given).
        var control: String?
        if let svc = x.range(of: "urn:schemas-upnp-org:service:AVTransport:"),
           let c = x.range(of: "<controlURL>", range: svc.upperBound..<x.endIndex),
           let e = x.range(of: "</controlURL>", range: c.upperBound..<x.endIndex) {
            let rel = x[c.upperBound..<e.lowerBound].trimmingCharacters(in: .whitespaces)
            let base = tag("URLBase").flatMap(URL.init(string:)) ?? url
            control = URL(string: rel, relativeTo: base)?.absoluteString
        }
        return TVDevice(name: Library.htmlText(tag("friendlyName") ?? url.host() ?? "TV"), location: location, control: control, udn: tag("UDN"))
    }

    /// GetTransportInfo + GetPositionInfo. Nil if the TV doesn't answer.
    static func status(_ control: String) async -> TVStatus? {
        func call(_ action: String) async -> String? { await soap(control, action) }
        func tag(_ x: String, _ t: String) -> String? {
            guard let a = x.range(of: "<\(t)>"), let b = x.range(of: "</\(t)>", range: a.upperBound..<x.endIndex) else { return nil }
            return String(x[a.upperBound..<b.lowerBound])
        }
        func secs(_ s: String?) -> Double {
            // TVs send an empty time while a video loads, and splitting "" gives no parts at all.
            guard let whole = s?.split(separator: ".").first else { return 0 }
            let p = whole.split(separator: ":").compactMap { Double($0) }
            return p.count == 3 ? p[0] * 3600 + p[1] * 60 + p[2] : 0
        }
        guard let info = await call("GetTransportInfo"), let state = tag(info, "CurrentTransportState") else { return nil }
        let pos = await call("GetPositionInfo") ?? ""
        return TVStatus(state: state, transportStatus: tag(info, "CurrentTransportStatus") ?? "OK",
                        position: secs(tag(pos, "RelTime")), duration: secs(tag(pos, "TrackDuration")))
    }

    /// Seeks to a time (direct play: the TV fetches that byte range itself).
    static func seek(_ control: String, to seconds: Double) async -> Bool {
        let s = Int(seconds)
        let t = String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        return await soap(control, "Seek", "<Unit>REL_TIME</Unit><Target>\(t)</Target>")?.contains("SeekResponse") == true
    }

    /// One AVTransport action; the reply body, or nil if the TV didn't answer.
    static func soap(_ control: String, _ action: String, _ extra: String = "") async -> String? {
            guard let url = URL(string: control) else { return nil }
            var r = URLRequest(url: url, timeoutInterval: 3)
            r.httpMethod = "POST"
            r.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
            r.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"", forHTTPHeaderField: "SOAPACTION")
            r.httpBody = Data("""
                <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
                s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) \
                xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID>\(extra)</u:\(action)></s:Body></s:Envelope>
                """.utf8)
            guard let (d, _) = try? await URLSession.shared.data(for: r) else { return nil }
            return String(data: d, encoding: .utf8)
    }
}

// MARK: - A process in its own pseudo-terminal (go2tv draws an interactive screen and needs one)

final class PTYProcess: @unchecked Sendable {
    private let pid: pid_t
    private let master: Int32
    private let lock = NSLock()
    private var _finished = false
    var finished: Bool { lock.withLock { _finished } }

    /// `log`: where its screen output goes (kept for diagnosing a cast that doesn't start).
    init?(_ exe: String, _ args: [String], log: URL? = nil, onExit: @escaping @Sendable () -> Void) {
        let argv: [UnsafeMutablePointer<CChar>?] = ([exe] + args).map { strdup($0) } + [nil]
        // An app opened from the Dock has no TERM, and go2tv's screen won't start without one.
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var m: Int32 = 0
        var size = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
        let p = forkpty(&m, nil, nil, &size)
        if p == 0 { execve(exe, argv, envp); _exit(127) }   // child: nothing but exec after fork
        guard p > 0 else { return nil }
        pid = p
        master = m
        // Drain its screen output (to the log) so it never blocks; report when it exits.
        let fd = m
        if let log { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let out = log.flatMap { try? FileHandle(forWritingTo: $0) }
        Thread.detachNewThread { [self] in
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(fd, &buf, buf.count)
                if n <= 0 { break }
                out?.write(Data(buf[0..<n]))
            }
            try? out?.close()
            var st: Int32 = 0
            waitpid(p, &st, 0)
            lock.withLock { _finished = true }
            close(fd)
            onExit()
        }
    }

    /// Types into its terminal (go2tv's keys: p, arrows, Esc).
    func send(_ keys: String) {
        guard !finished else { return }
        _ = keys.withCString { write(master, $0, strlen($0)) }
    }

    /// Presses Esc (go2tv's "stop and exit": it tells the TV to stop), then makes sure.
    func stop() {
        guard !finished else { return }
        send("\u{1b}")
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in if !finished { kill(pid, SIGTERM) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [self] in if !finished { kill(pid, SIGKILL) } }
    }

    /// Stops it the same way, synchronously; for quitting the app.
    func stopNow() {
        guard !finished else { return }
        send("\u{1b}")
        for _ in 0..<15 where !finished { usleep(100_000) }
        if !finished { kill(pid, SIGTERM) }
    }

    func waitUntilExit(timeout: Double) async {
        let end = Date().addingTimeInterval(timeout)
        while !finished && Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
