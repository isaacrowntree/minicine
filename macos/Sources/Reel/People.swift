import AppKit
import SwiftUI

/// A person from the cast/crew, looked up by name on IMDb's public suggestion service (no key): their IMDb page,
/// photo and what they're known for. Cached on disk (people.json, photos in art/) so hover cards work offline.
struct Person: Codable, Hashable, Sendable {
    let name: String
    let imdbID: String?
    let knownFor: String?
    let photo: String?        // file name in Paths.art
    var url: URL? { imdbID.flatMap { URL(string: "https://www.imdb.com/name/\($0)/") } }
}

@MainActor @Observable
final class People {
    static let shared = People()
    private(set) var people: [String: Person] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    private static let file = Paths.data.appending(path: "people.json")

    init() {
        if let d = try? Data(contentsOf: People.file), let p = try? JSONDecoder().decode([String: Person].self, from: d) { people = p }
    }

    func load(_ name: String) async {
        guard people[name] == nil, !loading.contains(name) else { return }
        loading.insert(name)
        defer { loading.remove(name) }
        guard let p = await People.lookup(name) else { return }
        people[name] = p
        if let d = try? JSONEncoder().encode(people) { try? d.write(to: People.file, options: .atomic) }
    }

    nonisolated static func lookup(_ name: String) async -> Person? {
        let q = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        guard let url = URL(string: "https://v3.sg.media-imdb.com/suggestion/x/\(q).json"),
              let (d, _) = try? await URLSession.shared.data(from: url),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let results = j["d"] as? [[String: Any]] else { return nil }
        // People only (nm…); the exact name first.
        let names = results.filter { ($0["id"] as? String)?.hasPrefix("nm") == true }
        guard let r = names.first(where: { ($0["l"] as? String)?.caseInsensitiveCompare(name) == .orderedSame }) ?? names.first else {
            return Person(name: name, imdbID: nil, knownFor: nil, photo: nil)
        }
        let id = r["id"] as? String
        var photo: String?
        if let id, let img = (r["i"] as? [String: Any])?["imageUrl"] as? String {
            // IMDb image URLs take size options before the extension.
            let small = img.replacingOccurrences(of: ".jpg", with: "._V1_QL80_UX360_.jpg")
            if let u = URL(string: small), let (data, resp) = try? await URLSession.shared.data(from: u),
               (resp as? HTTPURLResponse)?.statusCode == 200, NSImage(data: data) != nil {
                let f = "person-\(id).jpg"
                try? data.write(to: Paths.art.appending(path: f))
                photo = f
            }
        }
        return Person(name: name, imdbID: id, knownFor: r["s"] as? String, photo: photo)
    }
}

/// Names that each show a card with the person's photo and an IMDb link when hovered.
struct PeopleFact: View {
    let label: String
    let names: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundStyle(Color.dim)
            FlowText(names: names)
        }
    }
}

private struct FlowText: View {
    let names: [String]
    var body: some View {
        // Wraps like text: "A, B, C".
        WrapLayout(spacing: 0, lineSpacing: 2) {
            ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                HStack(spacing: 0) {
                    PersonName(name: n)
                    if i < names.count - 1 { Text(", ") }
                }
            }
        }
        .font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.92))
    }
}

struct PersonName: View {
    let name: String
    @State private var overName = false
    @State private var overCard = false
    @State private var shown = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        Text(name)
            .underline(overName, color: .white.opacity(0.5))
            .onHover { overName = $0; update() }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                PersonCard(name: name).onHover { overCard = $0; update() }
            }
            .task(id: overName) { if overName { await People.shared.load(name) } }
    }

    /// Opens after a short hover; stays open while the pointer is on the name or the card, so its link can be clicked.
    private func update() {
        pending?.cancel()
        let want = overName || overCard
        guard want != shown else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(want ? 350 : 250))
            if !Task.isCancelled { shown = overName || overCard }
        }
    }
}

struct PersonCard: View {
    let name: String
    private var person: Person? { People.shared.people[name] }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let f = person?.photo, let img = NSImage(contentsOf: Paths.art.appending(path: f)) {
                    Image(nsImage: img).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.white.opacity(0.06)
                        if person == nil { ProgressView().controlSize(.small) }
                        else { Image(systemName: "person.fill").font(.system(size: 30)).foregroundStyle(Color.dim) }
                    }
                }
            }
            .frame(width: 96, height: 128)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.system(size: 15, weight: .semibold))
                if let k = person?.knownFor { Text(k).font(.system(size: 12.5)).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 4)
                if let url = person?.url {
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            Text("IMDb").font(.system(size: 10, weight: .heavy)).foregroundStyle(.black)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: RoundedRectangle(cornerRadius: 3))
                            Text("Open on IMDb").font(.system(size: 12.5, weight: .medium))
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .buttonStyle(.plain).pointerStyle(.link)
                }
            }
            .frame(width: 190, alignment: .leading)
        }
        .padding(14)
        .frame(height: 156)
    }
}

/// Lays children out left to right, wrapping to new lines.
struct WrapLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 0
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { y += lineH + lineSpacing; x = 0; lineH = 0 }
            x += sz.width + spacing; lineH = max(lineH, sz.height); widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxW), height: y + lineH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { y += lineH + lineSpacing; x = bounds.minX; lineH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing; lineH = max(lineH, sz.height)
        }
    }
}
