import AppKit
import Foundation

/// `Minicine --dump-tracks [folder]`: prints each file's tracks and what Minicine would pick. For checking the picker against real files.
enum Diagnostics {
    /// One reading as tests/names.txt writes it: "episode: Show S1E5", "movie: Film (2024)", "video: Clip".
    static func describe(_ p: Parsed) -> String {
        "\(p.kind.rawValue): \(p.title)" + (p.kind == .episode ? " S\(p.season ?? 1)E\(p.episode ?? 0)" : p.year.map { " (\($0))" } ?? "")
    }

    /// `Minicine --check-names tests/names.txt`: reads the listed (made-up) files and compares with the expected readings.
    static func checkNamesIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--check-names"), i + 1 < args.count,
              let text = try? String(contentsOfFile: args[i + 1], encoding: .utf8) else { return }
        let root = URL(fileURLWithPath: "/library")
        let cases = text.split(separator: "\n").filter { !$0.hasPrefix("#") && !String($0).trimmed.isEmpty }.map { $0.split(separator: "\t").map(String.init) }
        let files: [(url: URL, duration: Double)] = cases.map { (root.appending(path: $0[0]), (Double($0[1]) ?? 0) * 60) }
        var bad = 0
        for (c, parsed) in zip(cases, Parser.parseAll(files, roots: [root])) {
            var p = parsed
            if p.kind == Kind.movie && p.year == nil && (Double(c[1]) ?? 0) < 40 { p.kind = Kind.video }
            if describe(p) != c[2] { bad += 1; print("FAIL \(c[0])\n  expected \(c[2])\n  got      \(describe(p))") }
        }
        print(bad == 0 ? "names: all \(cases.count) read as expected" : "names: \(bad) of \(cases.count) wrong")
        exit(bad == 0 ? 0 : 1)
    }

    /// `Minicine --dump-names [folder]`: how every video in the folder is read (kind, title, season, episode), one per line,
    /// sorted. `minicine-cli --dump-names` must print the same.
    static func dumpNamesIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--dump-names") else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: i + 1 < args.count ? args[i + 1] : Paths.home.appending(path: "Downloads").path).standardizedFileURL
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let files = Library.walk([root])
            let probes = await Library.probeAll(files.map(\.url))
            let playable = files.compactMap { f in probes[f.url].flatMap { $0.duration >= Library.minSeconds ? (f.url, $0.duration) : nil } }
            let names = Parser.parseAll(playable, roots: [root])
            var lines: [String] = []
            for ((url, _), var p) in zip(playable, names) {
                if p.kind == .movie && p.year == nil, let d = probes[url]?.duration, d < 40 * 60 { p.kind = .video }
                let rel = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
                lines.append("\(rel)\t\(describe(p))")
            }
            print(lines.sorted().joined(separator: "\n"))
            done.signal()
        }
        done.wait()
        exit(0)
    }

    static func dumpTracksIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--dump-tracks") else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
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

import SwiftUI

/// `Minicine --render-detail <search> <out.png> [width]`: draws a title's detail screen to a PNG without opening a window.
@MainActor
enum DetailRenderer {
    /// `Minicine --render-home <out.png> [height]`: the home screen at 1400x900 (the window's default layout size), or taller
    /// to show the rows further down.
    static func renderHomeIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-home"), i + 1 < args.count else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let height = i + 2 < args.count ? CGFloat(Double(args[i + 2]) ?? 900) : 900
        let lib = Library()
        Backdrop.shared.refresh()   // shown when the library is empty
        // MINICINE_RENDER_LOADING=1: the screen as it looks before the first scan finishes.
        if ProcessInfo.processInfo.environment["MINICINE_RENDER_LOADING"] == nil {
            let deadline = Date().addingTimeInterval(90)
            while !lib.loaded && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            RunLoop.main.run(until: Date().addingTimeInterval(10))   // metadata + artwork
            preload(lib.titles)
        }
        let view = ContentView().environment(lib).environment(\.minicineStatic, true).environment(\.colorScheme, .dark).frame(width: 1400, height: height).background(Color.bg)
        write(view, to: URL(fileURLWithPath: args[i + 1]))
    }

    /// `Minicine --render-onboarding <out.png>`: the first-launch screen.
    static func renderOnboardingIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-onboarding"), i + 1 < args.count else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let view = OnboardingView().environment(Library()).environment(\.minicineStatic, true).frame(width: 1400, height: 900)
        write(view, to: URL(fileURLWithPath: args[i + 1]))
    }

    static func preload(_ titles: [Title]) {
        let store = ImageStore.shared
        for t in titles {
            for it in (t.type == .show ? t.episodes : [t.item]) {
                store.preload(key: "thumb:" + it.id, file: Paths.thumbs.appending(path: "\(it.id)-w1920.jpg"))
            }
            if let b = t.meta?.backdrop, let u = t.meta?.backdropURL { store.preload(key: "art:" + b, file: u) }
            if let u = t.meta?.logoURL { store.preload(key: "logo:" + u.path, file: u) }
        }
    }

    static func write<V: View>(_ view: V, to out: URL) {
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { print("render failed"); exit(1) }
        try? png.write(to: out)
        print("wrote \(out.path)")
        exit(0)
    }

    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-detail"), i + 2 < args.count else { return }
        // Never show up or take focus: no Dock icon, no activation.
        NSApplication.shared.setActivationPolicy(.prohibited)
        let query = args[i + 1].lowercased(), out = URL(fileURLWithPath: args[i + 2])
        let width = i + 3 < args.count ? CGFloat(Double(args[i + 3]) ?? 1020) : 1020
        let lib = Library()
        let deadline = Date().addingTimeInterval(60)
        while !lib.loaded && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        RunLoop.main.run(until: Date().addingTimeInterval(10))   // let metadata refresh
        guard let t = lib.titles.first(where: { $0.displayTitle.lowercased().contains(query) || $0.title.lowercased().contains(query) }) else {
            print("no title matches \(query)"); exit(1)
        }
        let store = ImageStore.shared
        let items = t.type == .show ? t.episodes : [t.item]
        for it in items { store.preload(key: "thumb:" + it.id, file: Paths.thumbs.appending(path: "\(it.id)-w1920.jpg")) }
        if let b = t.meta?.backdrop, let u = t.meta?.backdropURL { store.preload(key: "art:" + b, file: u) }
        if let u = t.meta?.logoURL { store.preload(key: "logo:" + u.path, file: u) }
        for e in t.meta?.episodes ?? [] {
            guard let s = e.still, let remote = URL(string: s) else { continue }
            let f = ImageStore.cacheFile(for: remote)
            if !FileManager.default.fileExists(atPath: f.path), let d = try? Data(contentsOf: remote), NSImage(data: d) != nil { try? d.write(to: f) }
            if FileManager.default.fileExists(atPath: f.path) { store.preload(key: "remote:" + s, file: f) } else { store.markFailed("remote:" + s) }
        }
        let view = DetailView(title: t, close: {}, trash: { _ in }, renderWidth: width)
            .environment(lib)
            .environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { print("render failed"); exit(1) }
        try? png.write(to: out)
        print("wrote \(out.path) \(Int(img.size.width))x\(Int(img.size.height))")
        exit(0)
    }
}

/// MINICINE_DEMO=1: plays a scripted tour of the UI's motion (for recordings). Never touches the real mouse or keyboard.
enum Demo {
    static let note = Notification.Name("minicine.demo")
    /// Demo-mode trace (MINICINE_DEMO_LOG=path), for checking geometry against recordings.
    static func log(_ s: String) {
        guard let p = ProcessInfo.processInfo.environment["MINICINE_DEMO_LOG"] else { return }
        let line = "\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime)) \(s)\n"
        if let h = FileHandle(forWritingAtPath: p) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(toFile: p, atomically: true, encoding: .utf8) }
    }
    enum Step { case focus(Int, Int), pointer(CGPoint?), open(Int, Int), close, tab(Tab), hero(Int), markWatched(Int, Int) }

    @MainActor static func startIfAsked() {
        let mode = ProcessInfo.processInfo.environment["MINICINE_DEMO"]
        guard mode == "1" || mode == "zoom" || mode?.hasPrefix("details:") == true else { return }
        let k = Motion.slow
        // MINICINE_DEMO=zoom: only open and close details, on three different cards, for frame-by-frame checks.
        let zoom: [(Double, Step)] = [
            (5, .open(1, 1)), (2.5 * k, .close), (2.5 * k, .open(1, 2)), (2.5 * k, .close), (2.5 * k, .open(0, 1)), (2.5 * k, .close),
        ]
        if let m = mode, m.hasPrefix("details:") {   // MINICINE_DEMO=details:r,c opens one title and stays there
            let rc = m.dropFirst(8).split(separator: ",").compactMap { Int($0) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                NotificationCenter.default.post(name: note, object: Step.open(rc[0], rc[1]))
            }
            return
        }
        let steps: [(Double, Step)] = mode == "zoom" ? zoom : [
            (4, .focus(1, 1)), (1.2, .pointer(CGPoint(x: 0.15, y: 0.2))), (0.9, .pointer(CGPoint(x: 0.85, y: 0.3))),
            (0.9, .pointer(CGPoint(x: 0.7, y: 0.85))), (0.9, .pointer(nil)), (0.6, .open(1, 1)), (2.2 * k, .close),
            (1.6 * k, .hero(1)), (1.4 * k, .hero(2)), (1.4 * k, .tab(.movie)), (1.2 * k, .tab(.show)), (1.2 * k, .tab(.home)),
        ]
        Task { @MainActor in
            for (wait, step) in steps {
                try? await Task.sleep(for: .seconds(wait))
                NotificationCenter.default.post(name: note, object: step)
            }
        }
    }
}

/// `Minicine --cast-test <title search> <tv address or description URL> [seconds]`: finds the TV, casts the title through
/// go2tv exactly as the menu does, waits, stops, and prints what happened. Never opens a window.
@MainActor enum CastTest {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--cast-test"), i + 2 < args.count else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let query = args[i + 1], tvAddr = args[i + 2], secs = i + 3 < args.count ? Double(args[i + 3]) ?? 8 : 8
        let lib = Shared.library
        let c = Casting.shared
        let saved = c.addresses
        c.addresses = [tvAddr]
        let deadline = Date().addingTimeInterval(60)
        while !lib.loaded && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        c.search(force: true)
        let end = Date().addingTimeInterval(8)
        while (c.searching || c.devices.isEmpty) && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        print("found TVs:", c.devices.map { "\($0.name) <\($0.location)>" })
        guard let tv = c.devices.first, let t = lib.findTitle(query) else {
            print("no TV or no title"); Casting.defaults.set(saved, forKey: Casting.addressesKey); exit(1)
        }
        let item = t.type == .show ? t.episodes[0] : t.item
        let r = lib.trackChoice(item).resolved(for: item)
        print("casting \(item.url.lastPathComponent): audio=\(r.audio?.n ?? 0) sub=\(r.sub?.n ?? 0)")
        print("TV control:", tv.control ?? "none")
        func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func tvState() -> TVStatus? {
            guard let ctl = tv.control else { return nil }
            var r: TVStatus?; var done = false
            Task { r = await SSDP.status(ctl); done = true }
            while !done { pump(0.05) }
            return r
        }
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { print(ok ? "  ✓" : "  ✗", what); if !ok { failures.append(what) } }
        let t0 = Date()
        c.cast(item, to: tv, lib: lib)
        var last = ""
        while !c.started && c.active != nil && Date().timeIntervalSince(t0) < 90 {
            pump(0.5)
            let line = c.statusLine()
            if line != last { print(String(format: "%5.1fs", Date().timeIntervalSince(t0)), line); last = line }
        }
        check(c.started, "TV reports PLAYING (after \(Int(Date().timeIntervalSince(t0)))s)")
        if c.started {
            pump(secs)
            let a = tvState(); pump(4); let b = tvState()
            print("  ", c.statusLine())
            check((b?.position ?? 0) > (a?.position ?? 0), "position advances (\(a?.position ?? -1) → \(b?.position ?? -1))")
            if item.resume > 30, item.resume < (b?.duration ?? 0) * 0.92 { check((b?.position ?? 0) >= item.resume - 5, "resumed near \(Int(item.resume))s") }
            c.togglePause(); pump(4)
            check(tvState()?.state == "PAUSED_PLAYBACK", "pause → \(tvState()?.state ?? "?")")
            c.togglePause(); pump(4)
            check(tvState()?.state == "PLAYING", "play again → \(tvState()?.state ?? "?")")
            let before = tvState()?.position ?? 0
            c.skip(forward: true); pump(6)
            let after = tvState()?.position ?? 0
            check(after - before >= 20, "forward 30s (\(before) → \(after))")
        }
        c.stop()
        pump(5)
        check(c.active == nil, "Minicine's cast ended")
        // Right after Stop some TVs (LG) don't answer for a moment while they go back to their home screen.
        var finalState = "?"
        for _ in 0..<10 { if let st = tvState()?.state { finalState = st; break }; pump(1) }
        check(["STOPPED", "NO_MEDIA_PRESENT"].contains(finalState), "TV stopped (\(finalState))")
        print(failures.isEmpty ? "PASS" : "FAIL: \(failures.joined(separator: "; "))")
        print("go2tv said:", Casting.lastError(Paths.data.appending(path: "cast/go2tv.log")) ?? "-")
        Casting.defaults.set(saved, forKey: Casting.addressesKey)
        exit(0)
    }
}
