import CryptoKit
import Foundation

struct Probe: Codable, Hashable, Sendable {
    var duration: Double
    var width: Int
    var height: Int
    var codec: String
    var bitDepth: Int
    var hdr: String          // "", "HDR10", "HLG", "DV"
    var channels: Int
    var audioLangs: [String]
    var subs: Int
    var tracks: [Track]?
}

/// One audio or subtitle stream. `n` is its 1-based position among streams of its type (= mpv's aid/sid).
struct Track: Codable, Hashable, Sendable, Identifiable {
    var type: String          // "audio" | "sub"
    var n: Int
    var lang: String
    var title: String
    var codec: String
    var channels: Int
    var isDefault: Bool
    var forced: Bool
    var id: String { "\(type)\(n)" }

    static let langNames = ["jpn": "Japanese", "ja": "Japanese", "eng": "English", "en": "English", "spa": "Spanish", "es": "Spanish",
                            "fre": "French", "fra": "French", "ger": "German", "deu": "German", "ita": "Italian", "por": "Portuguese",
                            "kor": "Korean", "chi": "Chinese", "zho": "Chinese", "hin": "Hindi", "tam": "Tamil", "tel": "Telugu",
                            "rus": "Russian", "ara": "Arabic"]
    var language: String {
        if lang.isEmpty || lang.lowercased() == "und" { return type == "audio" ? "Original audio" : "Unlabelled" }
        return Track.langNames[lang.lowercased()] ?? lang.uppercased()
    }
    var isJapanese: Bool { ["jpn", "ja", "jp"].contains(lang.lowercased()) || title.lowercased().contains("japanese") }
    var isEnglish: Bool { ["eng", "en"].contains(lang.lowercased()) || title.lowercased().contains("english") }
    var label: String {
        var parts = [language]
        let codecName = ["aac": "AAC", "ac3": "Dolby Digital", "eac3": "Dolby Digital+", "truehd": "TrueHD", "dts": "DTS", "flac": "FLAC",
                         "opus": "Opus", "ass": "ASS", "subrip": "SRT", "hdmv_pgs_subtitle": "PGS", "mov_text": "Text"][codec] ?? codec.uppercased()
        if type == "audio" { parts.append("\(codecName) \(channels >= 8 ? "7.1" : channels >= 6 ? "5.1" : channels == 1 ? "mono" : "stereo")") }
        else { parts.append(codecName) }
        if !title.isEmpty && title.lowercased() != language.lowercased() { parts.insert("“\(title)”", at: 1) }
        if forced { parts.append("forced") }
        if isDefault { parts.append("default") }
        return parts.joined(separator: " · ")
    }
    /// Stable description used to match tracks across files.
    var key: String { "\(lang.lowercased())|\(title.lowercased())|\(codec)" }
}

enum Kind: String, Codable, Sendable { case movie, episode, video }

struct Parsed: Sendable {
    var title: String
    var year: Int? = nil
    var season: Int? = nil
    var episode: Int? = nil
    var kind: Kind
}

struct Meta: Codable, Hashable, Sendable {
    var poster: String?
    var backdrop: String?
    var logo: String?
    var imdbID: String?
    var overview: String?
    var rating: Double?
    var tmdbTitle: String?
    var year: Int?
    var genres: [String]?
    var cast: [String]?
    var director: [String]?
    var writer: [String]?
    var country: String?
    var awards: String?
    var status: String?        // shows: "Continuing", "Ended"
    var runtime: String?       // "24 min"
    var released: String?      // ISO date of first release
    var episodes: [EpisodeMeta]?
    var trailers: [String]?    // YouTube video IDs, best first
    var version: Int?          // bump Library.metaVersion to refetch older entries

    func episode(_ season: Int?, _ number: Int?) -> EpisodeMeta? {
        episodes?.first { $0.season == (season ?? 1) && $0.episode == number }
    }

    var backdropURL: URL? { backdrop.map { Paths.art.appending(path: $0) } }
    var logoURL: URL? { logo.map { Paths.art.appending(path: $0) } }
}

struct EpisodeMeta: Codable, Hashable, Sendable {
    var season: Int
    var episode: Int
    var name: String
    var overview: String?
    var still: String?        // official episode image (remote URL)
    var aired: String? = nil  // ISO date it first aired
    var rating: Double? = nil
}

extension Meta {
    var imdbURL: URL? { imdbID.flatMap { URL(string: "https://www.imdb.com/title/\($0)/") } }
}

/// "13 Sep 2024" from an ISO date ("2024-09-13T00:00:00.000Z").
func formatAirDate(_ iso: String?) -> String? {
    guard let iso, iso.count >= 10 else { return nil }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from: String(iso.prefix(10))) else { return nil }
    return d.formatted(.dateTime.day().month(.abbreviated).year())
}

struct Item: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    var title: String
    var year: Int?
    var season: Int?
    var episode: Int?
    var kind: Kind
    var probe: Probe
    var size: Int64
    var added: Date
    var resume: Double
    var lastPlayed: Date?
    var watched = false

    var audioTracks: [Track] { probe.tracks?.filter { $0.type == "audio" } ?? [] }
    var subTracks: [Track] { probe.tracks?.filter { $0.type == "sub" } ?? [] }
    /// Same signature = same track layout (typically the same release group / series).
    var trackSignature: String { md5((probe.tracks ?? []).map { "\($0.type):\($0.lang.lowercased())|\($0.title.lowercased())|\($0.forced)" }.joined(separator: "\n")) }

    var showKey: String? { kind == .episode ? Item.normalize(title) : nil }
    var metaKey: String { kind == .episode ? "tv:\(showKey!)" : "movie:\(title.lowercased())|\(year.map(String.init) ?? "")" }
    var progress: Double { probe.duration > 0 ? min(1, resume / probe.duration) : 0 }
    var inProgress: Bool { progress > 0.02 && progress < 0.92 }
    var res: String {
        let w = probe.width, h = probe.height
        return w >= 3200 || h >= 2000 ? "4K" : w >= 1800 || h >= 1000 ? "HD" : w >= 1200 ? "720p" : "SD"
    }
    var fancy: Bool { !probe.hdr.isEmpty || res == "4K" }
    var badges: [String] {
        var b = [res]
        if !probe.hdr.isEmpty { b.append(probe.hdr == "DV" ? "DOLBY VISION" : probe.hdr) }
        if probe.bitDepth >= 10 { b.append("\(probe.bitDepth)-BIT") }
        if probe.channels >= 6 { b.append(probe.channels == 8 ? "7.1" : "5.1") }
        return b
    }
    var epLabel: String { "S\(season ?? 1) · E\(episode ?? 0)" }
    var codecName: String {
        ["hevc": "HEVC", "h264": "H.264", "av1": "AV1", "vp9": "VP9", "mpeg4": "MPEG-4"][probe.codec] ?? probe.codec.uppercased()
    }
    var techLine: String {
        "\(probe.width)×\(probe.height) · \(probe.bitDepth)-bit \(codecName) · \(probe.channels)ch audio"
            + (probe.audioLangs.isEmpty ? "" : " (\(probe.audioLangs.joined(separator: ", ")))")
            + " · \(probe.subs) subtitle track\(probe.subs == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().replacing(Parser.nonAlnum, with: " ").trimmingCharacters(in: .whitespaces)
    }
}

enum TitleType: String, Sendable { case movie, show, video }

/// What the library shows as one tile: a movie, a clip, or a show grouping its episodes.
struct Title: Identifiable, Sendable {
    let id: String
    let type: TitleType
    let title: String
    var episodes: [Item] = []
    var item: Item             // movie itself, or the show's next/in-progress episode
    var meta: Meta?
    var added: Date
    var played: Date?

    var displayTitle: String { meta?.tmdbTitle ?? title }
    var displayYear: Int? { meta?.year ?? item.year }
    var playLabel: String {
        if item.inProgress { return type == .show ? "Resume \(item.epLabel)" : "Resume" }
        return type == .show ? "Play \(item.epLabel)" : "Play"
    }
}

func formatDuration(_ sec: Double) -> String {
    let h = Int(sec) / 3600, m = Int((sec.truncatingRemainder(dividingBy: 3600) / 60).rounded())
    return h > 0 ? "\(h)h \(m)m" : "\(m)m"
}

func md5(_ s: String) -> String {
    Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

// MARK: - Filename parsing

extension String {
    func firstMatch(_ r: NSRegularExpression) -> [String?]? {
        guard let m = r.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: self).map { String(self[$0]) } }
    }
    func replacing(_ r: NSRegularExpression, with t: String) -> String {
        r.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: t)
    }
    func matches(_ r: NSRegularExpression) -> Bool {
        r.firstMatch(in: self, range: NSRange(startIndex..., in: self)) != nil
    }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Parser {
    private static func re(_ p: String, ci: Bool = false) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: ci ? [.caseInsensitive] : [])
    }
    static let nonAlnum = re(#"[^a-z0-9]+"#)
    static let leadingGroups = re(#"^(\[[^\]]*\]\s*)+"#)
    static let dotsUnderscores = re(#"[._]"#)
    static let ws = re(#"\s+"#)
    static let sxe = re(#"^(.*?)[\s\-]*\bS(\d{1,2})[\s.]?E(\d{1,3})\b"#, ci: true)
    static let nxn = re(#"^(.*?)[\s\-]*\b(\d{1,2})x(\d{2,3})\b"#)
    static let dashEp = re(#"^(.*?)\s+-\s+(?:E|Ep\.?\s?)?(\d{1,4})(?:v\d)?(?=\s|$|\[|\()"#, ci: true)
    static let yearOnly = re(#"^(19|20)\d\d$"#)
    static let year = re(#"^(.*?)[\s(\[]+((?:19|20)\d\d)(?:[)\]\s]|$)"#)
    static let quality = re(#"\b(2160p|1080p|720p|576p|480p|4k|uhd|web[- ]?dl|webrip|web|bluray|blu-ray|bdrip|brrip|hdtv|dvdrip|remux|x264|x265|h264|h265|hevc|avc|10bit|8bit|hdr10\+?|hdr|dv|dolby|atmos|ddp?5\.1|aac|dts|truehd|proper|repack|extended|unrated|imax|amzn|nf|dsnp|hmax|atvp|multi|dual[- ]audio)\b"#, ci: true)
    static let sample = re(#"\bsample\b"#, ci: true)
    // clean()
    private static let brackets = re(#"\[[^\]]*\]|\{[^}]*\}"#)
    private static let parens = re(#"\((?!(19|20)\d\d\))[^)]*\)"#)
    private static let seps = re(#"[._]+"#)
    private static let trailingDash = re(#"\s+-\s*$"#)
    private static let multiSpace = re(#"\s{2,}"#)
    private static let trailingJunk = re(#"[\s\-–:(\[]+$"#)

    static func clean(_ s: String) -> String {
        s.replacing(brackets, with: " ").replacing(parens, with: " ").replacing(seps, with: " ")
            .replacing(trailingDash, with: "").replacing(multiSpace, with: " ").trimmed
            .replacing(trailingJunk, with: "").trimmed
    }

    static func parseName(_ raw: String) -> Parsed {
        var s = raw.replacing(leadingGroups, with: "")
        if !s.contains(" ") || s.filter({ $0 == "." }).count > 2 { s = s.replacing(dotsUnderscores, with: " ") }
        s = s.replacing(ws, with: " ")

        if let m = s.firstMatch(sxe) ?? s.firstMatch(nxn), let t = m[1], !t.trimmed.isEmpty {
            return Parsed(title: clean(t), season: Int(m[2]!), episode: Int(m[3]!), kind: .episode)
        }
        if let m = s.firstMatch(dashEp), let t = m[1], !t.trimmed.isEmpty, let n = m[2], !n.matches(yearOnly) {
            return Parsed(title: clean(t), season: 1, episode: Int(n), kind: .episode)
        }
        if let m = s.firstMatch(year), let t = m[1], !t.trimmed.isEmpty {
            return Parsed(title: clean(t), year: Int(m[2]!), kind: .movie)
        }
        if let q = quality.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), q.range.location > 0,
           let r = Range(NSRange(location: 0, length: q.range.location), in: s) {
            return Parsed(title: clean(String(s[r])), kind: .movie)
        }
        let c = clean(s)
        return Parsed(title: c.isEmpty ? raw : c, kind: .video)
    }

    /// Parses the filename; if that gives nothing useful, tries the release-named parent folder.
    static func parse(_ url: URL, roots: [URL]) -> Parsed {
        let p = parseName(url.deletingPathExtension().lastPathComponent)
        guard p.kind == .video else { return p }
        let parent = url.deletingLastPathComponent()
        if !roots.contains(where: { $0.standardizedFileURL == parent.standardizedFileURL }) {
            let f = parseName(parent.lastPathComponent)
            if f.kind == .movie { return f }
        }
        return p
    }
}

extension Collection {
    /// Nil instead of empty (for optional metadata fields).
    var orNil: Self? { isEmpty ? nil : self }
}
