import AppKit
import Foundation

/// `Reel --dump-tracks [folder]`: prints each file's tracks and what Reel would pick. For checking the picker against real files.
enum Diagnostics {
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

/// `Reel --render-detail <search> <out.png> [width]`: draws a title's detail screen to a PNG without opening a window.
@MainActor
enum DetailRenderer {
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
        RunLoop.main.run(until: Date().addingTimeInterval(8))   // let metadata refresh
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
            if !FileManager.default.fileExists(atPath: f.path), let d = try? Data(contentsOf: remote) { try? d.write(to: f) }
            store.preload(key: "remote:" + s, file: f)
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
