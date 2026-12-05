import AppKit
import SwiftUI

/// A backdrop from a popular film or show (Cinemeta's "top" lists, the same free source as Minicine's metadata; no key)
/// behind the empty and first-launch screens, so an empty Minicine still looks like a place for films. The last one is
/// kept on disk, so it shows offline too.
@MainActor @Observable
final class Backdrop {
    static let shared = Backdrop()
    struct Photo: Codable { let title: String; let imdbID: String; let file: String }
    private(set) var photo: Photo?
    private(set) var image: NSImage?
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var refreshed = false
    private static let saved = Paths.data.appending(path: "backdrop.json")

    init() {
        if let d = try? Data(contentsOf: Backdrop.saved), let p = try? JSONDecoder().decode(Photo.self, from: d),
           let img = NSImage(contentsOf: Paths.art.appending(path: p.file)) { photo = p; image = img }
    }

    /// A new one once per launch (the saved one shows until it arrives).
    func refresh() {
        guard !loading, !refreshed else { return }
        loading = true
        Task {
            defer { loading = false }
            let type = Bool.random() ? "movie" : "series"
            guard let url = URL(string: "https://v3-cinemeta.strem.io/catalog/\(type)/top.json"),
                  let (d, _) = try? await URLSession.shared.data(from: url),
                  let metas = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["metas"] as? [[String: Any]] else { return }
            for pick in metas.shuffled().prefix(4) {
                guard let id = pick["imdb_id"] as? String ?? pick["id"] as? String, id.hasPrefix("tt"),
                      let img = URL(string: "https://images.metahub.space/background/large/\(id)/img"),
                      let (data, resp) = try? await URLSession.shared.data(from: img),
                      (resp as? HTTPURLResponse)?.statusCode == 200, let image = NSImage(data: data), image.size.width > image.size.height
                else { continue }
                try? FileManager.default.createDirectory(at: Paths.art, withIntermediateDirectories: true)
                try? data.write(to: Paths.art.appending(path: "backdrop.jpg"))
                let p = Photo(title: Library.htmlText(pick["name"] as? String ?? ""), imdbID: id, file: "backdrop.jpg")
                try? JSONEncoder().encode(p).write(to: Backdrop.saved)
                refreshed = true
                withAnimation(.easeInOut(duration: 1.2)) { photo = p; self.image = image }
                return
            }
        }
    }
}

/// The backdrop, darkened so text on it stays readable, with where it's from (a link to the title on IMDb).
struct BackdropView: View {
    private var b: Backdrop { .shared }
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let img = b.image {
                // In an overlay of an empty view, so the photo's own size can never widen the page.
                Color.clear
                    .overlay { Image(nsImage: img).resizable().scaledToFill() }
                    .clipped()
                    .overlay(Color.black.opacity(0.45))
                    // Darker in the middle, behind the words and buttons; darker at the edges, like a vignette.
                    .overlay(RadialGradient(colors: [Color.bg.opacity(0.78), Color.bg.opacity(0.35)], center: .center, startRadius: 60, endRadius: 520))
                    .overlay(LinearGradient(colors: [Color.bg.opacity(0.75), .clear, Color.bg.opacity(0.9)], startPoint: .top, endPoint: .bottom))
                    .id(b.photo?.file ?? "")
                    .transition(.opacity)
                if let p = b.photo, !p.title.isEmpty, let url = URL(string: "https://www.imdb.com/title/\(p.imdbID)/") {
                    Link(destination: url) {
                        Text("From \(p.title)").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain).pointerStyle(.link)
                    .padding(16)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(true)
        .onAppear { b.refresh() }
    }
}
