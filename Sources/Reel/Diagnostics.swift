import Foundation

/// `Reel --dump-tracks [folder]`: prints each file's tracks and what Reel would pick. For checking the picker against real files.
enum Diagnostics {
    static func dumpTracksIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--dump-tracks") else { return }
        let root = URL(fileURLWithPath: i + 1 < args.count ? args[i + 1] : Paths.home.appending(path: "Downloads").path)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for f in Library.walk([root]) {
                guard let p = await Library.probe(f.url), p.duration >= 30 else { continue }
                let parsed = Parser.parse(f.url, roots: [root])
                let item = Item(id: "", url: f.url, title: parsed.title, year: parsed.year, season: parsed.season, episode: parsed.episode,
                                kind: parsed.kind, probe: p, size: f.size, added: f.created, resume: 0)
                let c = TrackPicker.choose(item, pattern: nil, show: nil)
                print("\n== \(f.url.lastPathComponent)")
                for t in item.audioTracks { print("   A\(t.n) \(t.label)\(t.n == c.audio?.n ? "   <== audio" : "")") }
                for t in item.subTracks { print("   S\(t.n) \(t.label)\(t.n == c.sub?.n ? "   <== subs" : "")") }
                print("   -> \(c.source): \(c.note)")
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }
}
