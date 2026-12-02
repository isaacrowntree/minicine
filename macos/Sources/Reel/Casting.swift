import AppKit
import Darwin
import Foundation

/// A TV (UPnP/DLNA media renderer) found on the network or added by address.
struct TVDevice: Identifiable, Hashable, Sendable {
    let name: String
    let location: String      // device description URL, what go2tv's -t takes
    var id: String { location }
}

/// "Play on TV" through go2tv (https://github.com/alexballas/go2tv), run like IINA: Reel finds the TVs, picks the
/// tracks, and hands the file to go2tv, which serves it to the TV over DLNA.
@MainActor @Observable
final class Casting {
    static let shared = Casting()

    private(set) var devices: [TVDevice] = []
    private(set) var searching = false
    private(set) var active: (title: String, tv: String, note: String?)?
    @ObservationIgnored private var session: PTYProcess?
    @ObservationIgnored private var lastSearch = Date.distantPast

    static let addressesKey = "tvAddresses"
    var addresses: [String] {
        get { UserDefaults.standard.stringArray(forKey: Casting.addressesKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Casting.addressesKey); search(force: true) }
    }

    static var go2tv: String? {
        ["/Applications/Go2TV.app/Contents/MacOS/go2tv", "\(NSHomeDirectory())/Applications/Go2TV.app/Contents/MacOS/go2tv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? Shell.tool("go2tv")
    }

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
            var found: [TVDevice] = []
            for loc in locations {
                if let d = await SSDP.describe(loc) { found.append(d) }
            }
            let sorted = found.sorted { $0.name < $1.name }
            await MainActor.run {
                self.devices = sorted
                self.searching = false
            }
        }
    }

    // MARK: Playing

    func cast(_ item: Item, to tv: TVDevice, lib: Library) {
        guard let exe = Casting.go2tv else { Casting.askForGo2TV(); return }
        stop()
        let r = lib.trackChoice(item).resolved(for: item)
        let defaultAudio = item.audioTracks.first(where: \.isDefault) ?? item.audioTracks.first
        Task {
            // Subtitles go to the TV as a file. go2tv stops serving that file when it re-streams for another audio
            // track, so with subtitles the original file plays (direct play, HDR intact) and the TV's remote picks audio.
            var subFile: URL?
            if let sub = r.sub { subFile = await Casting.extractSubtitles(item, sub) }
            var args = ["-v", item.url.path, "-t", tv.location]
            var note: String?
            if let subFile { args += ["-s", subFile.path] }
            if let a = r.audio, a.n != defaultAudio?.n {
                if subFile == nil {
                    args += ["-a", String(a.n)]
                    if let ff = Shell.tool("ffmpeg") { args += ["-ffmpeg", ff] }
                } else {
                    note = "Choose \(a.language) audio with your TV remote (audio track \(a.n))."
                }
            }
            if r.sub != nil && subFile == nil { note = "These subtitles are pictures; turn them on with your TV remote." }
            guard let p = PTYProcess(exe, args, onExit: { [weak self] in
                Task { @MainActor in self?.session = nil; self?.active = nil }
            }) else { lib.showToast("Couldn’t start go2tv"); return }
            session = p
            active = (item.kind == .episode ? "\(item.title) \(item.epLabel)" : item.title, tv.name, note)
            lib.markPlayed(item)
            lib.showToast("Playing on \(tv.name)", item: item)
        }
    }

    func stop() {
        session?.stop()
        session = nil
        active = nil
    }

    /// Text subtitle track → .srt next to Reel's data, for go2tv's -s. Picture subtitles (PGS, DVD) can't be converted.
    static func extractSubtitles(_ item: Item, _ sub: Track) async -> URL? {
        guard ["subrip", "ass", "ssa", "mov_text", "webvtt", "text"].contains(sub.codec), let ff = Shell.tool("ffmpeg") else { return nil }
        let dir = Paths.data.appending(path: "cast")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appending(path: "\(item.id)-s\(sub.n).srt")
        await Shell.run(ff, ["-v", "error", "-y", "-i", item.url.path, "-map", "0:s:\(sub.n - 1)", "-c:s", "srt", out.path], timeout: 120)
        return FileManager.default.fileExists(atPath: out.path) ? out : nil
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
        return TVDevice(name: Library.htmlText(tag("friendlyName") ?? url.host() ?? "TV"), location: location)
    }
}

// MARK: - A process in its own pseudo-terminal (go2tv draws an interactive screen and needs one)

final class PTYProcess: @unchecked Sendable {
    private let pid: pid_t
    private let master: Int32
    private var finished = false

    init?(_ exe: String, _ args: [String], onExit: @escaping @Sendable () -> Void) {
        let argv: [UnsafeMutablePointer<CChar>?] = ([exe] + args).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var m: Int32 = 0
        let p = forkpty(&m, nil, nil, nil)
        if p == 0 { execv(exe, argv); _exit(127) }   // child: nothing but exec after fork
        guard p > 0 else { return nil }
        pid = p
        master = m
        // Drain its screen output so it never blocks; report when it exits.
        let fd = m
        Thread.detachNewThread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 4096)
            while read(fd, &buf, buf.count) > 0 {}
            var st: Int32 = 0
            waitpid(p, &st, 0)
            close(fd)
            self?.finished = true
            onExit()
        }
    }

    /// Presses Esc (go2tv's "stop and exit"), then makes sure.
    func stop() {
        guard !finished else { return }
        var esc: UInt8 = 0x1b
        _ = write(master, &esc, 1)
        let p = pid
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { kill(p, SIGTERM) }
    }
}
