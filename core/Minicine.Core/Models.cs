using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

namespace Minicine;

public sealed record Probe
{
    public double Duration { get; init; }
    public int Width { get; init; }
    public int Height { get; init; }
    public string Codec { get; init; } = "";
    public int BitDepth { get; init; }
    public string Hdr { get; init; } = "";          // "", "HDR10", "HLG", "DV"
    public int Channels { get; init; }
    public List<string> AudioLangs { get; init; } = [];
    public int Subs { get; init; }
    public List<Track>? Tracks { get; init; }
}

/// One audio or subtitle stream. N is its 1-based position among streams of its type (= mpv's aid/sid).
public sealed record Track
{
    public string Type { get; init; } = "";         // "audio" | "sub"
    public int N { get; init; }
    public string Lang { get; init; } = "";
    public string Title { get; init; } = "";
    public string Codec { get; init; } = "";
    public int Channels { get; init; }
    public bool IsDefault { get; init; }
    public bool Forced { get; init; }

    static readonly Dictionary<string, string> LangNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["jpn"] = "Japanese", ["ja"] = "Japanese", ["eng"] = "English", ["en"] = "English", ["spa"] = "Spanish", ["es"] = "Spanish",
        ["fre"] = "French", ["fra"] = "French", ["ger"] = "German", ["deu"] = "German", ["ita"] = "Italian", ["por"] = "Portuguese",
        ["kor"] = "Korean", ["chi"] = "Chinese", ["zho"] = "Chinese", ["hin"] = "Hindi", ["tam"] = "Tamil", ["tel"] = "Telugu",
        ["rus"] = "Russian", ["ara"] = "Arabic",
    };

    [JsonIgnore] public bool Unlabelled => Lang.Length == 0 || Lang.Equals("und", StringComparison.OrdinalIgnoreCase);
    [JsonIgnore] public string Language => Unlabelled ? (Type == "audio" ? "Original audio" : "Unlabelled")
        : LangNames.TryGetValue(Lang, out var n) ? n : Lang.ToUpperInvariant();
    [JsonIgnore] public bool IsJapanese => Lang.ToLowerInvariant() is "jpn" or "ja" or "jp" || Title.Contains("japanese", StringComparison.OrdinalIgnoreCase);
    [JsonIgnore] public bool IsEnglish => Lang.ToLowerInvariant() is "eng" or "en" || Title.Contains("english", StringComparison.OrdinalIgnoreCase);

    static readonly Dictionary<string, string> CodecNames = new()
    {
        ["aac"] = "AAC", ["ac3"] = "Dolby Digital", ["eac3"] = "Dolby Digital+", ["truehd"] = "TrueHD", ["dts"] = "DTS", ["flac"] = "FLAC",
        ["opus"] = "Opus", ["ass"] = "ASS", ["subrip"] = "SRT", ["hdmv_pgs_subtitle"] = "PGS", ["mov_text"] = "Text",
    };

    /// Full description for menus: Japanese · “Full” · AAC stereo · default
    [JsonIgnore] public string Label
    {
        get
        {
            var parts = new List<string> { Language };
            var codec = CodecNames.TryGetValue(Codec, out var c) ? c : Codec.ToUpperInvariant();
            parts.Add(Type == "audio" ? $"{codec} {(Channels >= 8 ? "7.1" : Channels >= 6 ? "5.1" : Channels == 1 ? "mono" : "stereo")}" : codec);
            if (Title.Length > 0 && !Title.Equals(Language, StringComparison.OrdinalIgnoreCase)) parts.Insert(1, $"“{Title}”");
            if (Forced) parts.Add("forced");
            if (IsDefault) parts.Add("default");
            return string.Join(" · ", parts);
        }
    }

    static readonly System.Text.RegularExpressions.Regex Kind = new(@"full|dialog|sign|song|forced|sdh|\bcc\b|commentary|dub|alternate|descriptive|honorific|lyrics",
        System.Text.RegularExpressions.RegexOptions.IgnoreCase);

    /// Short name for buttons: the track's own title only when it says what kind of track it is.
    public string ShortName(IEnumerable<Track> all)
    {
        static string Name(Track x) => Kind.IsMatch(x.Title) ? $"{x.Language} · {x.Title}" : x.Language;
        var n = Name(this);
        return all.Count(t => Name(t) == n) > 1 ? $"{n} (track {N})" : n;
    }
}

public enum Kind { Movie, Episode, Video }

public sealed record Parsed(string Title, int? Year = null, int? Season = null, int? Episode = null, Kind Kind = Kind.Video);

public sealed record EpisodeMeta(int Season, int Episode, string Name, string? Overview, string? Still, string? Aired = null, double? Rating = null)
{
    /// "13 Sep 2024".
    [JsonIgnore] public string? AiredText => Util.FormatAirDate(Aired);
}

public sealed record Meta
{
    public string? Name { get; init; }
    public int? Year { get; init; }
    public string? Overview { get; init; }
    public double? Rating { get; init; }
    public List<string>? Genres { get; init; }
    public List<string>? Cast { get; init; }
    public List<string>? Director { get; init; }
    public List<string>? Writer { get; init; }
    public string? Country { get; init; }
    public string? Awards { get; init; }
    public string? Status { get; init; }     // shows: "Continuing", "Ended"
    public string? Runtime { get; init; }    // "24 min"
    public string? Released { get; init; }   // ISO date of first release
    public List<string>? Trailers { get; init; }   // YouTube video IDs, best first
    public List<EpisodeMeta>? Episodes { get; init; }
    public string? ImdbId { get; init; }
    public string? Backdrop { get; init; }   // file name in Paths.Art
    public string? Poster { get; init; }
    public string? Logo { get; init; }
    public int Version { get; init; }

    public EpisodeMeta? EpisodeFor(int? season, int? episode) => Episodes?.FirstOrDefault(e => e.Season == (season ?? 1) && e.Episode == episode);
    [JsonIgnore] public string? BackdropPath => Backdrop is null ? null : Path.Combine(Paths.Art, Backdrop);
    [JsonIgnore] public string? ImdbUrl => ImdbId is { Length: > 0 } id ? $"https://www.imdb.com/title/{id}/" : null;
    [JsonIgnore] public string? ReleasedText => Util.FormatAirDate(Released);
    [JsonIgnore] public string? LogoPath => Logo is null ? null : Path.Combine(Paths.Art, Logo);
}

public sealed class Item
{
    public required string Id { get; init; }
    public required string Path { get; init; }
    public required string Title { get; set; }
    public int? Year { get; set; }
    public int? Season { get; set; }
    public int? Episode { get; set; }
    public Kind Kind { get; set; }
    public required Probe Probe { get; init; }
    public long Size { get; init; }
    public DateTime Added { get; init; }
    public double Resume { get; set; }
    public DateTime? LastPlayed { get; set; }
    public bool Watched { get; set; }

    public IReadOnlyList<Track> AudioTracks => Probe.Tracks?.Where(t => t.Type == "audio").ToList() ?? [];
    public IReadOnlyList<Track> SubTracks => Probe.Tracks?.Where(t => t.Type == "sub").ToList() ?? [];
    /// Same signature = same track layout (typically the same release group / series).
    public string TrackSignature => Util.Md5(string.Join("\n", (Probe.Tracks ?? []).Select(t =>
        $"{t.Type}:{t.Lang.ToLowerInvariant()}|{t.Title.ToLowerInvariant()}|{(t.Forced ? "true" : "false")}")));
    public string? ShowKey => Kind == Kind.Episode ? Util.Normalize(Title) : null;
    public string MetaKey => Kind == Kind.Episode ? $"tv:{ShowKey}" : $"movie:{Title.ToLowerInvariant()}|{Year?.ToString() ?? ""}";
    public double Progress => Probe.Duration > 0 ? Math.Min(1, Resume / Probe.Duration) : 0;
    public bool InProgress => Progress > 0.02 && Progress < 0.92;
    public string Res => Probe.Width >= 3200 || Probe.Height >= 2000 ? "4K" : Probe.Width >= 1800 || Probe.Height >= 1000 ? "HD" : Probe.Width >= 1200 ? "720p" : "SD";
    public bool Fancy => Probe.Hdr.Length > 0 || Res == "4K";
    public IReadOnlyList<string> Badges
    {
        get
        {
            var b = new List<string> { Res };
            if (Probe.Hdr.Length > 0) b.Add(Probe.Hdr == "DV" ? "DOLBY VISION" : Probe.Hdr);
            if (Probe.BitDepth >= 10) b.Add($"{Probe.BitDepth}-BIT");
            if (Probe.Channels >= 6) b.Add(Probe.Channels == 8 ? "7.1" : "5.1");
            return b;
        }
    }
    public string EpLabel => Season == 0 ? $"Special {Episode ?? 0}" : $"S{Season ?? 1} · E{Episode ?? 0}";
    public string CodecName => Probe.Codec switch { "hevc" => "HEVC", "h264" => "H.264", "av1" => "AV1", "vp9" => "VP9", "mpeg4" => "MPEG-4", var c => c.ToUpperInvariant() };
    public string VideoLine => string.Join(" · ", new[] { Res == "4K" ? "4K" : $"{Probe.Height}p", Probe.Hdr == "DV" ? "Dolby Vision" : Probe.Hdr, $"{Probe.BitDepth}-bit {CodecName}" }.Where(s => s.Length > 0));
}

public enum TitleType { Movie, Show, Video }

/// What the library shows as one tile: a movie, a clip, or a show grouping its episodes.
public sealed class Title
{
    public required string Id { get; init; }
    public required TitleType Type { get; init; }
    public required string Name { get; init; }
    public List<Item> Episodes { get; } = [];
    public required Item Item { get; set; }       // the movie, or the show's next/in-progress episode
    public Meta? Meta { get; set; }
    public DateTime Added { get; set; }
    public DateTime? Played { get; set; }

    public string DisplayTitle => Meta?.Name ?? Name;
    public int? DisplayYear => Meta?.Year ?? Item.Year;
    public string PlayLabel => Item.InProgress
        ? (Type == TitleType.Show ? $"Resume {Item.EpLabel}" : "Resume")
        : (Type == TitleType.Show ? $"Play {Item.EpLabel}" : "Play");
    public bool AllWatched => Type == TitleType.Show ? Episodes.All(e => e.Watched) : Item.Watched;
}

public static class Util
{
    /// Cinemeta text sometimes arrives HTML-escaped ("O&apos;Dea").
    public static string Text(string s) => s.Contains('&') ? System.Net.WebUtility.HtmlDecode(s) : s;
    /// "13 Sep 2024" from an ISO date ("2024-09-13T00:00:00.000Z").
    public static string? FormatAirDate(string? iso) =>
        iso is { Length: >= 10 } && DateTime.TryParseExact(iso[..10], "yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out var d)
            ? d.ToString("d MMM yyyy", System.Globalization.CultureInfo.InvariantCulture) : null;
    public static string Md5(string s) => Convert.ToHexStringLower(MD5.HashData(Encoding.UTF8.GetBytes(s)));
    public static string Normalize(string s) => System.Text.RegularExpressions.Regex.Replace(s.ToLowerInvariant(), "[^a-z0-9]+", " ").Trim();
    public static string Duration(double sec)
    {
        var h = (int)sec / 3600; var m = (int)Math.Round(sec % 3600 / 60);
        return h > 0 ? $"{h}h {m}m" : $"{m}m";
    }
    public static string Clock(double t)
    {
        var s = (int)Math.Max(0, t); var h = s / 3600; var m = s % 3600 / 60; var sec = s % 60;
        return h > 0 ? $"{h}:{m:00}:{sec:00}" : $"{m}:{sec:00}";
    }
    public static string Bytes(long b) => b >= 1_000_000_000 ? $"{b / 1e9:0.##} GB" : $"{b / 1e6:0} MB";
}
