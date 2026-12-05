import Foundation
import AppKit

/// The actions behind the local API (api/openapi.json). The models and router are generated (Api.Generated.swift);
/// this is the part the Mac writes. Mirrors core/Minicine.Core/Remote.cs (MinicineApi), which Windows and Linux use.
@MainActor struct MinicineAPIImpl: MinicineAPI {
    let lib: Library
    private var casting: Casting { .shared }

    static func summary(_ t: Title) -> ApiTitleSummary {
        ApiTitleSummary(id: t.id, name: t.displayTitle, kind: t.type.rawValue, year: t.displayYear, rating: t.meta?.rating,
                        genres: t.meta?.genres ?? [], watched: t.type == .show ? t.episodes.allSatisfy(\.watched) : t.item.watched,
                        inProgress: t.item.inProgress, next: t.type == .show ? t.item.epLabel : nil, imdb: t.meta?.imdbURL?.absoluteString)
    }

    private func label(_ i: Item) -> String { i.kind == .episode ? "\(i.title) \(i.epLabel)" : i.title }
    private func fail(_ m: String) -> ApiResult { ApiResult(ok: false, message: m) }
    private func notFound(_ title: String?) -> String { (title ?? "").isEmpty ? "Say which title (title or id)" : "Nothing called “\(title!)” in Minicine" }

    private func find(_ id: String?, _ title: String?) -> Title? {
        if let id, !id.isEmpty { return lib.titles.first { $0.id == id } }
        if let title, !title.isEmpty { return lib.findTitle(title) }
        return nil
    }

    /// The title's item to play: a show's asked-for episode, else its next one.
    private func pick(_ t: Title, _ season: Int?, _ episode: Int?) -> Item? {
        guard t.type == .show, let e = episode else { return t.item }
        return t.episodes.first { ($0.season ?? 1) == (season ?? 1) && $0.episode == e }
    }

    func status() async -> ApiStatus {
        let p = lib.player
        var s = ApiStatus(version: ApiRouter.version, platform: "macos")
        if let cur = p.current { s.player = ApiPlayerStatus(title: label(cur), position: p.position, duration: p.duration, paused: p.paused) }
        if let c = casting.current {
            s.cast = ApiCastStatus(title: c.title, tv: c.tv.name, state: casting.status?.state, position: casting.status?.position,
                                   duration: casting.status?.duration, line: casting.statusLine())
        }
        return s
    }

    func library() async -> ApiLibraryList { ApiLibraryList(titles: lib.titles.map(Self.summary)) }

    private static func address(_ t: TVDevice) -> String { URL(string: t.location)?.host() ?? t.location }

    private func findTVs() async -> [TVDevice] {
        casting.search(force: true)
        for _ in 0..<50 where casting.searching { try? await Task.sleep(for: .milliseconds(100)) }
        return casting.devices
    }

    func tvs() async -> ApiTVList { ApiTVList(tvs: await findTVs().map { ApiTV(name: $0.name, address: Self.address($0)) }) }

    func play(_ body: ApiPlayRequest) async -> ApiResult {
        guard let t = find(body.id, body.title) else { return fail(notFound(body.title)) }
        guard let item = pick(t, body.season, body.episode) else { return fail("\(t.displayTitle) has no S\(body.season ?? 1) · E\(body.episode ?? 0)") }
        lib.play(item, fromStart: body.fromStart ?? false)
        return ApiResult(ok: true, message: "Playing \(label(item))", title: Self.summary(t))
    }

    func continueWatching() async -> ApiResult {
        guard let t = lib.continueTitle else { return fail("Nothing to continue") }
        lib.play(t.item)
        return ApiResult(ok: true, message: "Playing \(label(t.item))", title: Self.summary(t))
    }

    func pause() async -> ApiResult {
        if casting.current != nil { casting.togglePause(); return ApiResult(ok: true, message: "Paused or resumed on the TV") }
        if lib.player.isActive { lib.player.togglePause(); return ApiResult(ok: true, message: lib.player.paused ? "Playing" : "Paused") }
        return fail("Nothing is playing")
    }

    func next() async -> ApiResult {
        if let c = casting.current {
            guard let n = lib.episode(after: c.item) else { return fail("That was the last episode") }
            casting.cast(n, to: c.tv, lib: lib)
            return ApiResult(ok: true, message: "Playing \(label(n)) on \(c.tv.name)")
        }
        guard let cur = lib.player.current else { return fail("Nothing is playing") }
        guard let n = lib.episode(after: cur) else { return fail("That was the last episode") }
        lib.play(n)
        return ApiResult(ok: true, message: "Playing \(label(n))")
    }

    func stop() async -> ApiResult {
        let any = casting.current != nil || lib.player.isActive
        casting.stop()
        lib.player.stop()
        return any ? ApiResult(ok: true, message: "Stopped") : fail("Nothing is playing")
    }

    func open(_ body: ApiTitleRequest) async -> ApiResult {
        guard let t = find(body.id, body.title) else { return fail(notFound(body.title)) }
        AppCommand.open(t.id).send()
        return ApiResult(ok: true, message: "Showing \(t.displayTitle)", title: Self.summary(t))
    }

    func search(_ body: ApiSearchRequest) async -> ApiResult {
        AppCommand.search(body.query).send()
        return ApiResult(ok: true, message: "Searching for “\(body.query)”")
    }

    func cast(_ body: ApiCastRequest) async -> ApiResult {
        guard Casting.go2tv != nil else { return fail("Play on TV needs go2tv: brew install --cask go2tv") }
        guard let t = find(body.id, body.title) else { return fail(notFound(body.title)) }
        guard let item = pick(t, body.season, body.episode) else { return fail("\(t.displayTitle) has no S\(body.season ?? 1) · E\(body.episode ?? 0)") }
        let tvs = await findTVs()
        guard !tvs.isEmpty else { return fail("No TVs found. Add yours by address in Settings.") }
        let want = body.tv?.trimmingCharacters(in: .whitespaces) ?? ""
        let tv = want.isEmpty ? (tvs.count == 1 ? tvs[0] : nil)
            : tvs.first { $0.name.caseInsensitiveCompare(want) == .orderedSame || Self.address($0) == want || $0.location == want }
              ?? tvs.first { $0.name.localizedCaseInsensitiveContains(want) }
        guard let tv else { return fail("Which TV? \(tvs.map(\.name).joined(separator: ", "))") }
        casting.cast(item, to: tv, lib: lib)
        return ApiResult(ok: true, message: "Playing \(label(item)) on \(tv.name)", title: Self.summary(t))
    }
}

/// The control channel the `minicine` command talks to: a Unix socket in Minicine's data folder that only your user can open;
/// nothing on the network can reach it. One line of JSON per request, {"method","path","body"}, answered with
/// {"status","body"} through the generated ApiRouter. Off until turned on in Settings. Same as core/Minicine.Core/Remote.cs.
@MainActor @Observable
final class ApiServer {
    static let shared = ApiServer()
    static let key = "apiEnabled"
    nonisolated static var endpoint: String {
        ProcessInfo.processInfo.environment["MINICINE_CONTROL"] ?? Paths.data.appending(path: "minicine-control.sock").path
    }
    private(set) var running = false
    private(set) var error: String?
    @ObservationIgnored private var fd: Int32 = -1
    @ObservationIgnored private var source: DispatchSourceRead?

    var enabled: Bool {
        get { Casting.defaults.bool(forKey: Self.key) }
        set { Casting.defaults.set(newValue, forKey: Self.key); apply() }
    }

    /// Starts or stops it to match the setting.
    func apply() {
        if enabled == running { return }
        if !enabled {
            source?.cancel(); source = nil
            unlink(Self.endpoint)
            running = false
            return
        }
        let path = Self.endpoint
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0, var addr = UnixSocket.address(path) else { error = "Couldn’t start: the socket path is too long"; return }
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, chmod(path, 0o600) == 0, listen(s, 8) == 0 else {
            error = "Couldn’t start: \(String(cString: strerror(errno)))"; close(s); return
        }
        fd = s
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let c = accept(self.fd, nil, nil)
                if c >= 0 { ControlConnection(c).start() }
            }
        }
        src.setCancelHandler { close(s) }
        src.resume()
        source = src
        running = true
        error = nil
    }
}

enum UnixSocket {
    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return addr
    }
}

/// One request line in, one reply line out.
@MainActor private final class ControlConnection {
    static var open: [ObjectIdentifier: ControlConnection] = [:]
    let handle: FileHandle
    var buf = Data()

    init(_ fd: Int32) { handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true) }

    func start() {
        Self.open[ObjectIdentifier(self)] = self
        handle.readabilityHandler = { [weak self] h in
            let d = h.availableData
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(d) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.finish() }
    }

    func finish() {
        handle.readabilityHandler = nil
        Self.open[ObjectIdentifier(self)] = nil
    }

    func received(_ d: Data) {
        if d.isEmpty { finish(); return }
        buf.append(d)
        guard buf.count <= 64 * 1024 else { reply(400, error("Request too large")); return }
        guard let nl = buf.firstIndex(of: 0x0A) else { return }
        let line = buf[..<nl]
        handle.readabilityHandler = nil
        guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let method = (j["method"] as? String)?.uppercased(), let path = j["path"] as? String else {
            reply(400, error("Send one line of JSON: {\"method\", \"path\", \"body\"}")); return
        }
        let body = j["body"].flatMap { $0 is NSNull ? nil : try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        Task { @MainActor in
            let (status, json) = await ApiRouter.dispatch(MinicineAPIImpl(lib: Shared.library), method: method, path: path, body: body)
            self.reply(status, json)
        }
    }

    private func error(_ m: String) -> Data { (try? JSONEncoder().encode(ApiResult(ok: false, message: m))) ?? Data() }

    func reply(_ status: Int, _ body: Data) {
        var out = Data("{\"status\":\(status),\"body\":".utf8)
        out.append(body.isEmpty ? Data("null".utf8) : body)
        out.append(Data("}\n".utf8))
        try? handle.write(contentsOf: out)
        finish()
    }
}

/// The `minicine` command on the Mac is Minicine itself: `Minicine play pioneer one` (or the `minicine` link Settings installs) sends
/// the request to the running app, prints the answer and exits without opening a window.
enum MinicineCommand {
    @MainActor static func runIfAsked() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard ApiCli.isCommand(args.first) else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        exit(run(args))
    }

    static func run(_ args: [String]) -> Int32 {
        let req: ApiCli.Request, json: Bool
        switch ApiCli.parse(args) {
        case .failure(.message(let m)):
            FileHandle.standardError.write(Data((m + "\n").utf8))
            return m == ApiCli.help ? 0 : 2
        case .success(let r): (req, json) = (r.0, r.json)
        }
        var line = Data(#"{"method":"\#(req.method)","path":"\#(req.path)","body":"#.utf8)
        line.append(req.body.isEmpty ? Data("null".utf8) : req.body)
        line.append(Data("}\n".utf8))
        guard let reply = exchange(line), let j = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
            FileHandle.standardError.write(Data("Minicine isn’t running, or the minicine command is off (Minicine’s Settings → Control from other apps).\n".utf8))
            return 3
        }
        let status = j["status"] as? Int ?? 500
        let body = j["body"] as? [String: Any] ?? [:]
        let ok = status == 200 && (body["ok"] as? Bool ?? true)
        if json, let d = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) {
            print(String(decoding: d, as: UTF8.self))
        } else {
            print(describe(req.path, body))
        }
        return ok ? 0 : 1
    }

    private static func exchange(_ line: Data) -> Data? {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0, var addr = UnixSocket.address(ApiServer.endpoint) else { return nil }
        defer { close(s) }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { return nil }
        _ = line.withUnsafeBytes { write(s, $0.baseAddress, line.count) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(s, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
            if out.last == 0x0A { break }
        }
        return out.isEmpty ? nil : out
    }

    /// The answer for a person: the message, or a short listing (same as core's MinicineCommand.Describe).
    static func describe(_ path: String, _ b: [String: Any]) -> String {
        func t(_ s: Double) -> String {
            let x = Int(s); return x >= 3600 ? String(format: "%d:%02d:%02d", x / 3600, x % 3600 / 60, x % 60) : String(format: "%d:%02d", x / 60, x % 60)
        }
        switch path {
        case "/api/status":
            var lines: [String] = []
            if let p = b["player"] as? [String: Any] {
                lines.append("\((p["paused"] as? Bool ?? false) ? "Paused" : "Playing"): \(p["title"] as? String ?? "") · \(t(p["position"] as? Double ?? 0)) of \(t(p["duration"] as? Double ?? 0))")
            }
            if let c = b["cast"] as? [String: Any] { lines.append("On \(c["tv"] as? String ?? ""): \(c["title"] as? String ?? "") · \(c["line"] as? String ?? "")") }
            return lines.isEmpty ? "Nothing is playing" : lines.joined(separator: "\n")
        case "/api/library":
            return ((b["titles"] as? [[String: Any]]) ?? []).map { x in
                var s = x["name"] as? String ?? ""
                if let y = x["year"] as? Int { s += " (\(y))" }
                if let n = x["next"] as? String { s += " · next \(n)" }
                if x["inProgress"] as? Bool == true { s += " · in progress" }
                return s
            }.joined(separator: "\n")
        case "/api/tvs":
            let tvs = ((b["tvs"] as? [[String: Any]]) ?? []).map { "\($0["name"] as? String ?? "") (\($0["address"] as? String ?? ""))" }
            return tvs.isEmpty ? "No TVs found" : tvs.joined(separator: "\n")
        default:
            return b["message"] as? String ?? ""
        }
    }

    /// Where `minicine` goes: Homebrew's bin if it's there and writable (already on the PATH), else ~/.local/bin.
    static var installDir: URL {
        let brew = URL(fileURLWithPath: "/opt/homebrew/bin")
        return FileManager.default.isWritableFile(atPath: brew.path) ? brew : Paths.home.appending(path: ".local/bin")
    }
    static var installed: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: installDir.appending(path: "minicine").path)) == Bundle.main.executablePath
    }
    /// Links `minicine` to this app's executable.
    static func install() -> String {
        guard let exe = Bundle.main.executablePath else { return "Couldn’t find Minicine’s executable" }
        let link = installDir.appending(path: "minicine")
        do {
            try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: exe)
        } catch { return "Couldn’t install it: \(error.localizedDescription)" }
        let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { $0 == installDir.path }
            || installDir.path == "/opt/homebrew/bin"
        return onPath ? "Installed. In a terminal, type: minicine help" : "Installed in \(installDir.path). Add that folder to your PATH, then type: minicine help"
    }
}
