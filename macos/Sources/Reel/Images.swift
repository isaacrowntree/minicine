import AppKit
import SwiftUI

enum Thumbnailer {
    /// A frame from inside the video. mpv tone-maps HDR/Dolby Vision properly (plain ffmpeg looks washed out);
    /// ffmpeg is the fallback, including for truncated files whose real length is shorter than the header says.
    static func thumbnail(for item: Item, gate: AsyncSemaphore) async -> URL? {
        let fm = FileManager.default
        let out = Paths.thumbs.appending(path: "\(item.id)-w1920.jpg")
        if fm.fileExists(atPath: out.path) { return out }
        await gate.wait()
        defer { Task { await gate.signal() } }
        if fm.fileExists(atPath: out.path) { return out }

        let at = max(5, item.probe.duration * (item.kind == .episode ? 0.3 : 0.18))
        let tmp = Paths.thumbs.appending(path: "tmp-\(item.id)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        if let mpv = Shell.tool("mpv") {
            await Shell.run(mpv, ["--no-config", "--really-quiet", "--start=\(String(format: "%.1f", at))", "--frames=1",
                                  "--sid=no", "--aid=no", "--vo=image", "--vo-image-format=jpg", "--vo-image-jpeg-quality=88",
                                  "--vo-image-outdir=\(tmp.path)", "--vf=scale=1920:-2", item.url.path], timeout: 90)
        }
        let f = tmp.appending(path: "00000001.jpg")
        if fm.fileExists(atPath: f.path) {
            try? fm.moveItem(at: f, to: out)
        } else if let ff = Shell.tool("ffmpeg") {
            for t in [at, 3] {
                await Shell.run(ff, ["-v", "error", "-y", "-ss", String(format: "%.1f", t), "-i", item.url.path, "-frames:v", "1",
                                     "-update", "1", "-vf", "scale=1920:-2:out_range=full,format=yuvj420p", "-q:v", "3", out.path], timeout: 90)
                if fm.fileExists(atPath: out.path) { break }
            }
        }
        try? fm.removeItem(at: tmp)
        return fm.fileExists(atPath: out.path) ? out : nil
    }
}

@MainActor @Observable
final class ImageStore {
    static let shared = ImageStore()
    private(set) var images: [String: NSImage] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private let gate = AsyncSemaphore(2)

    /// Where a downloaded remote image (episode still) is cached.
    nonisolated static func cacheFile(for remote: URL) -> URL { Paths.art.appending(path: "still-\(md5(remote.absoluteString).prefix(16)).jpg") }

    func loadRemote(_ remote: URL) async {
        let key = "remote:" + remote.absoluteString
        if images[key] != nil || loading.contains(key) { return }
        loading.insert(key)
        defer { loading.remove(key) }
        let file = ImageStore.cacheFile(for: remote)
        if !FileManager.default.fileExists(atPath: file.path) {
            guard let (d, r) = try? await URLSession.shared.data(from: remote), (r as? HTTPURLResponse)?.statusCode == 200,
                  NSImage(data: d) != nil else { failed.insert(key); return }
            try? d.write(to: file)
        }
        if let img = await Task.detached(operation: { NSImage(contentsOf: file) }).value { images[key] = img }
    }

    func markFailed(_ key: String) { failed.insert(key) }

    /// Synchronous preload from disk (offscreen rendering only).
    func preload(key: String, file: URL) { if let img = NSImage(contentsOf: file) { images[key] = img } }

    func load(key: String, item: Item?, file: URL?) async {
        if images[key] != nil || loading.contains(key) { return }
        loading.insert(key)
        defer { loading.remove(key) }
        var url = file
        if url == nil, let item { url = await Thumbnailer.thumbnail(for: item, gate: gate) }
        guard let url, let img = await Task.detached(operation: { NSImage(contentsOf: url) }).value else { return }
        images[key] = img
    }
}

/// The 16:9 picture for a title: the backdrop if metadata has one, else a frame from the video.
struct Artwork: View {
    let item: Item
    var meta: Meta?
    var preferFrame = false
    private var store: ImageStore { .shared }
    private var key: String {
        if !preferFrame, let b = meta?.backdrop { return "art:" + b }
        return "thumb:" + item.id
    }

    var body: some View {
        Color.panel
            .overlay {
                if let img = store.images[key] {
                    Image(nsImage: img).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.25), value: store.images[key] != nil)
            .task(id: key) {
                let file = preferFrame ? nil : meta?.backdropURL
                await store.load(key: key, item: file == nil ? item : nil, file: file)
            }
    }
}

struct LogoImage: View {
    let url: URL
    private var store: ImageStore { .shared }
    var body: some View {
        Group {
            if let img = store.images["logo:" + url.path] { Image(nsImage: img).resizable().scaledToFit() }
            else { Color.clear }
        }
        .task(id: url) { await store.load(key: "logo:" + url.path, item: nil, file: url) }
    }
}

/// Official episode still if Cinemeta has one, else a frame from the file.
struct EpisodeImage: View {
    let item: Item
    let still: URL?
    private var store: ImageStore { .shared }
    var body: some View {
        if let still, !store.failed.contains("remote:" + still.absoluteString) {
            Color.panel
                .overlay { if let img = store.images["remote:" + still.absoluteString] { Image(nsImage: img).resizable().scaledToFill() } }
                .clipped()
                .task(id: still) { await store.loadRemote(still) }
        } else {
            Artwork(item: item, preferFrame: true)
        }
    }
}
