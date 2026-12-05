import Foundation

/// A saved reference to a track: by position (for the exact same pattern) and by language/label (for a show's other releases).
struct TrackRef: Codable, Hashable, Sendable {
    var n: Int
    var lang: String
    var title: String
    var forced: Bool

    init(_ t: Track) { n = t.n; lang = t.lang; title = t.title; forced = t.forced }

    func find(in tracks: [Track], samePattern: Bool) -> Track? {
        if samePattern { return tracks.first { $0.n == n } }
        let l = lang.lowercased(), ti = title.lowercased()
        return tracks.first { $0.lang.lowercased() == l && $0.title.lowercased() == ti && $0.forced == forced }
            ?? (l.isEmpty || l == "und" ? nil : tracks.first { $0.lang.lowercased() == l && $0.forced == forced })
    }
}

struct TrackRule: Codable, Hashable, Sendable {
    var audio: TrackRef?
    var sub: TrackRef?
    var subOff: Bool
}

enum TrackSource { case pattern, show, auto, unsure, fileDefault }

struct TrackChoice {
    var audio: Track?
    var sub: Track?
    var subOff = false
    var source: TrackSource
    var note: String

    /// The exact tracks to play, as the title's page shows them. "File defaults" becomes the file's default audio
    /// track and its default subtitle track (or none), never "let the player decide": players differ.
    func resolved(for item: Item) -> (audio: Track?, sub: Track?) {
        let a = audio ?? item.audioTracks.first(where: \.isDefault) ?? item.audioTracks.first
        if subOff { return (a, nil) }
        return (a, sub ?? (source == .fileDefault ? item.subTracks.first(where: \.isDefault) : nil))
    }
}

enum TrackPicker {
    private static let signsSongs = try! NSRegularExpression(pattern: #"sign|song"#, options: .caseInsensitive)
    private static let sdh = try! NSRegularExpression(pattern: #"\b(sdh|cc)\b"#, options: .caseInsensitive)
    private static let full = try! NSRegularExpression(pattern: #"\bfull\b|dialog"#, options: .caseInsensitive)

    static func choose(_ item: Item, pattern: TrackRule?, show: TrackRule?) -> TrackChoice {
        let A = item.audioTracks, S = item.subTracks
        if let r = pattern {
            return TrackChoice(audio: r.audio?.find(in: A, samePattern: true), sub: r.sub?.find(in: S, samePattern: true),
                               subOff: r.subOff, source: .pattern, note: "Your choice for this track pattern")
        }
        if let r = show {
            let a = r.audio?.find(in: A, samePattern: false), s = r.sub?.find(in: S, samePattern: false)
            if (r.audio == nil || a != nil) && (r.sub == nil || r.subOff || s != nil) {
                return TrackChoice(audio: a, sub: s, subOff: r.subOff, source: .show, note: "Your choice for this show")
            }
        }

        // Anime: Japanese audio + full English subtitles, whatever the file's default flags say.
        // Anything else not in English (or unlabelled): keep the audio, add full English subtitles.
        let jp = A.first { $0.isJapanese }
        let unlabelled = A.count > 1 && A.contains { $0.lang.isEmpty || $0.lang.lowercased() == "und" }
        let sub = bestEnglishFull(S)
        if let jp {
            if let sub { return TrackChoice(audio: jp, sub: sub, source: .auto, note: "Japanese audio, full English subtitles") }
            if S.isEmpty || (!S.contains(where: \.isEnglish) && S.allSatisfy({ !$0.lang.isEmpty && $0.lang != "und" })) {
                return TrackChoice(audio: jp, sub: nil, source: .auto, note: "Japanese audio (no English subtitles in this file)")
            }
            return TrackChoice(audio: jp, sub: nil, source: .unsure,
                               note: "Couldn’t tell which subtitles are the full English ones. Pick once and Minicine will remember this pattern.")
        }
        if unlabelled {
            return TrackChoice(audio: nil, sub: sub, source: .unsure,
                               note: "Audio tracks aren’t labelled with a language. Pick once and Minicine will remember this pattern.")
        }
        let audio = A.first(where: \.isDefault) ?? A.first
        guard let audio, !audio.isEnglish, let sub else { return TrackChoice(source: .fileDefault, note: "") }
        let lang = audio.lang.isEmpty || audio.lang.lowercased() == "und" ? "Original" : audio.language
        return TrackChoice(audio: nil, sub: sub, source: .auto, note: "\(lang) audio, full English subtitles")
    }

    /// Full English dialogue subtitles: not forced, not signs & songs; "Full"/"Dialogue" preferred.
    static func bestEnglishFull(_ S: [Track]) -> Track? {
        let candidates = S.filter { $0.isEnglish || (S.count == 1 && ($0.lang.isEmpty || $0.lang.lowercased() == "und")) }
        let scored = candidates.enumerated().map { i, t -> (Track, Int, Int) in
            var sc = 0
            if t.forced || t.title.lowercased().contains("forced") { sc -= 100 }
            if t.title.matches(signsSongs) { sc -= 50 }
            if t.title.matches(full) { sc += 20 }
            if t.title.matches(sdh) { sc -= 3 }
            if t.isDefault { sc += 1 }
            return (t, sc, i)
        }
        return scored.filter { $0.1 > -50 }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.first?.0
    }
}
