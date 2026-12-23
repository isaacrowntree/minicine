using System.Text.RegularExpressions;

namespace Minicine;

/// Turns release-style file names into a title, year and episode number. Mirrors macos/Sources/Minicine/Models.swift.
public static partial class Parser
{
    const RegexOptions I = RegexOptions.IgnoreCase;
    static readonly Regex LeadingGroups = new(@"^(\[[^\]]*\]\s*)+");
    static readonly Regex DotsUnderscores = new(@"[._]");
    static readonly Regex Ws = new(@"\s+");
    static readonly Regex SxE = new(@"^(.*?)[\s\-]*\bS(\d{1,2})[\s.]?E(\d{1,3})\b", I);
    static readonly Regex NxN = new(@"^(.*?)[\s\-]*\b(\d{1,2})x(\d{2,3})\b");
    static readonly Regex DashEp = new(@"^(.*?)\s+-\s+(?:E|Ep\.?\s?)?(\d{1,4})(?:v\d)?(?=\s|$|\[|\()", I);
    static readonly Regex BareEp = new(@"^(.*?)[\s\-]*\bEP\.?\s?(\d{1,4})(?:v\d)?\b", I);
    static readonly Regex YearOnly = new(@"^(19|20)\d\d$");
    static readonly Regex Year = new(@"^(.*?)[\s(\[]+((?:19|20)\d\d)(?:[)\]\s]|$)");
    static readonly Regex Quality = new(@"\b(2160p|1080p|720p|576p|480p|4k|uhd|web[- ]?dl|webrip|web|bluray|blu-ray|bdrip|brrip|hdtv|dvdrip|remux|x264|x265|h264|h265|hevc|avc|10bit|8bit|hdr10\+?|hdr|dv|dolby|atmos|ddp?5\.1|aac|dts|truehd|proper|repack|extended|unrated|imax|amzn|nf|dsnp|hmax|atvp|multi|dual[- ]audio)\b", I);
    public static readonly Regex Sample = new(@"\bsample\b", I);
    static readonly Regex Brackets = new(@"\[[^\]]*\]|\{[^}]*\}");
    static readonly Regex Parens = new(@"\((?!(19|20)\d\d\))[^)]*\)");
    static readonly Regex Seps = new(@"[._]+");
    static readonly Regex TrailingDash = new(@"\s+-\s*$");
    static readonly Regex MultiSpace = new(@"\s{2,}");
    static readonly Regex TrailingJunk = new(@"[\s\-–:(\[]+$");

    public static string Clean(string s)
    {
        s = Brackets.Replace(s, " "); s = Parens.Replace(s, " "); s = Seps.Replace(s, " ");
        s = TrailingDash.Replace(s, ""); s = MultiSpace.Replace(s, " ").Trim();
        return TrailingJunk.Replace(s, "").Trim();
    }

    public static Parsed ParseName(string raw)
    {
        var s = LeadingGroups.Replace(raw, "");
        if (!s.Contains(' ') || s.Count(c => c == '.') > 2) s = DotsUnderscores.Replace(s, " ");
        s = Ws.Replace(s, " ");

        var m = SxE.Match(s);
        if (!m.Success) m = NxN.Match(s);
        if (m.Success && m.Groups[1].Value.Trim().Length > 0)
            return Episode(m.Groups[1].Value, int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value));
        m = DashEp.Match(s);
        if (m.Success && m.Groups[1].Value.Trim().Length > 0 && !YearOnly.IsMatch(m.Groups[2].Value))
            return Episode(m.Groups[1].Value, null, int.Parse(m.Groups[2].Value));
        m = BareEp.Match(Brackets.Replace(s, " "));
        if (m.Success && m.Groups[1].Value.Trim().Length > 0 && !YearOnly.IsMatch(m.Groups[2].Value))
            return Episode(m.Groups[1].Value, null, int.Parse(m.Groups[2].Value));
        m = Year.Match(s);
        if (m.Success && m.Groups[1].Value.Trim().Length > 0)
            return new(Clean(m.Groups[1].Value), Year: int.Parse(m.Groups[2].Value), Kind: Kind.Movie);
        var q = Quality.Match(s);
        if (q.Success && q.Index > 0) return new(Clean(s[..q.Index]), Kind: Kind.Movie);
        var c = Clean(s);
        return new(c.Length == 0 ? raw : c, Kind: Kind.Video);
    }

    /// "Show S3", "Show Season 3", "Show 3rd Season": the season is in the name.
    static readonly Regex TitleSeason = new(@"^(.*?)\s+(?:S(\d{1,2})|Season\s?(\d{1,2})|(\d{1,2})(?:st|nd|rd|th)\s+Season)$", I);
    /// "Show OVA": Cinemeta (like TVDB) files OVAs and specials as season 0 of the show.
    static readonly Regex SpecialSuffix = new(@"\s+(?:OVAs?|OAVs?|OADs?|Specials?)$", I);

    /// An episode: the season named in the title ("S3", "OVA") is taken out of it. `season` is null when the file didn't
    /// say (an explicit S01E05 wins over "S3" in the title, but not over "OVA"). Mirrors Parser.episode in Models.swift.
    public static Parsed Episode(string rawTitle, int? season, int? episode)
    {
        var t = Clean(rawTitle);
        var s = season;
        var m = TitleSeason.Match(t);
        if (m.Success && Clean(m.Groups[1].Value).Length > 0 && int.TryParse(m.Groups[2].Success ? m.Groups[2].Value : m.Groups[3].Success ? m.Groups[3].Value : m.Groups[4].Value, out var n))
        {
            t = Clean(m.Groups[1].Value);
            s ??= n;
        }
        if (SpecialSuffix.IsMatch(t) && Clean(SpecialSuffix.Replace(t, "")) is { Length: > 0 } b) { t = b; s = 0; }
        return new(t, Season: s ?? 1, Episode: episode, Kind: Kind.Episode);
    }

    // ---------- folder-aware parsing ----------

    static readonly Regex ExtrasFolder = new(@"^(extras?|bonus( features| material)?|special features|featurettes?|behind the scenes|deleted scenes|interviews|trailers|menus?|picture drama|misc( extras)?|nc ?(op|ed)s?|creditless|samples?)$", I);
    static readonly Regex SeasonFolder = new(@"^(?:season|series|s)\s?(\d{1,2})\b", I);
    static readonly Regex NumberToken = new(@"^(?:e|ep|#)?(\d{1,3})(?:v\d)?$", I);
    static readonly Regex TrailingEpWord = new(@"\s+(?:e|ep|episode|#)$", I);
    static readonly Regex FolderSeps = new(@"[\[\](){}._\-]+");
    static readonly Regex NameSeps = new(@"[\[\](){}._]+");

    static string FolderWords(string name) => Ws.Replace(FolderSeps.Replace(name, " "), " ").Trim().ToLowerInvariant();

    /// A readable name for a clip or extra: the whole file name, brackets kept as words.
    static string PlainName(string stem)
    {
        var s = Ws.Replace(NameSeps.Replace(LeadingGroups.Replace(stem, ""), " "), " ").Trim();
        s = TrailingJunk.Replace(s, "").Trim();
        return s.Length > 0 ? s : stem;
    }

    /// The words of a file name that can tell siblings apart (brackets dropped: they hold checksums and tags).
    static string[] Words(string stem)
    {
        var s = Seps.Replace(Parens.Replace(Brackets.Replace(LeadingGroups.Replace(stem, ""), " "), " "), " ");
        return s.Split([' ', '-'], StringSplitOptions.RemoveEmptyEntries);
    }

    static string Full(string p) => System.IO.Path.GetFullPath(p).TrimEnd('/', '\\');

    /// Parses every video at once, reading each in the light of its folder (extras folders, siblings that differ only by
    /// a number, "Season 2" folders, shorts numbered like the episodes). Mirrors Parser.parseAll in Models.swift;
    /// tests/names.txt is the shared check.
    public static List<Parsed> ParseAll(IReadOnlyList<(string Path, double Duration)> files, IEnumerable<string> roots)
    {
        var rootList = roots.ToList();
        var rootPaths = rootList.Select(Full).ToHashSet();
        var outp = files.Select(f => Parse(f.Path, rootList)).ToList();
        var extra = new bool[files.Count];

        IEnumerable<string> Folders(string path)
        {
            var d = System.IO.Path.GetDirectoryName(Full(path));
            for (var n = 0; d is { Length: > 0 } && !rootPaths.Contains(Full(d)) && n < 8; n++)
            {
                yield return d;
                d = System.IO.Path.GetDirectoryName(d);
            }
        }
        string Stem(int i) => System.IO.Path.GetFileNameWithoutExtension(files[i].Path);

        for (var i = 0; i < files.Count; i++)
            if (Folders(files[i].Path).Any(d => ExtrasFolder.IsMatch(FolderWords(System.IO.Path.GetFileName(d)))))
            {
                outp[i] = new(PlainName(Stem(i)), Kind: Kind.Video);
                extra[i] = true;
            }

        var byFolder = new Dictionary<string, List<int>>();
        for (var i = 0; i < files.Count; i++)
        {
            if (extra[i] || outp[i].Kind == Kind.Episode || outp[i].Year is not null) continue;
            var dir = System.IO.Path.GetDirectoryName(Full(files[i].Path)) ?? "";
            if (!byFolder.TryGetValue(dir, out var l)) byFolder[dir] = l = [];
            l.Add(i);
        }
        foreach (var (folder, idx) in byFolder)
        {
            if (idx.Count < 2) continue;
            var w = idx.Select(i => Words(Stem(i))).ToList();
            var patterns = new Dictionary<string, List<(int K, int N)>>();
            for (var k = 0; k < w.Count; k++)
                for (var j = 0; j < w[k].Length; j++)
                {
                    var m = NumberToken.Match(w[k][j]);
                    if (!m.Success) continue;
                    var p = w[k].Select(x => x.ToLowerInvariant()).ToArray(); p[j] = "#";
                    var key = $"{j}|{string.Join(' ', p)}";
                    if (!patterns.TryGetValue(key, out var hl)) patterns[key] = hl = [];
                    hl.Add((k, int.Parse(m.Groups[1].Value)));
                }
            var sm = SeasonFolder.Match(FolderWords(System.IO.Path.GetFileName(folder)));
            int? seasonFromFolder = sm.Success ? int.Parse(sm.Groups[1].Value) : null;
            var named = seasonFromFolder is not null ? System.IO.Path.GetDirectoryName(folder) ?? folder : folder;
            var done = new HashSet<int>();
            foreach (var (key, hits) in patterns.OrderByDescending(kv => kv.Value.Count))
            {
                var fresh = hits.Where(h => !done.Contains(h.K)).ToList();
                if (fresh.Count < 2 || fresh.Select(h => h.N).Distinct().Count() != fresh.Count) continue;
                if (fresh.Count < 3 && !fresh.All(h => files[idx[h.K]].Duration >= 15 * 60)) continue;
                var j = int.Parse(key[..key.IndexOf('|')]);
                var title = TrailingEpWord.Replace(Clean(string.Join(' ', w[fresh[0].K][..j])), "").Trim();
                if (title.Length == 0)
                {
                    if (rootPaths.Contains(Full(named))) continue;
                    title = ParseName(System.IO.Path.GetFileName(named)).Title;
                }
                if (title.Length == 0) continue;
                foreach (var (k, n) in fresh) { outp[idx[k]] = Episode(title, seasonFromFolder, n); done.Add(k); }
            }
        }

        var shows = new Dictionary<string, List<int>>();
        for (var i = 0; i < outp.Count; i++)
        {
            if (outp[i].Kind != Kind.Episode) continue;
            var key = $"{Util.Normalize(outp[i].Title)}|{outp[i].Season ?? 1}";
            if (!shows.TryGetValue(key, out var l)) shows[key] = l = [];
            l.Add(i);
        }
        foreach (var idx in shows.Values.Where(v => v.Count >= 4))
        {
            var d = idx.Select(i => files[i].Duration).OrderBy(x => x).ToList();
            var median = d[d.Count / 2];
            foreach (var i in idx.Where(i => files[i].Duration < median * 0.35)) outp[i] = new(PlainName(Stem(i)), Kind: Kind.Video);
        }
        return outp;
    }

    /// One reading as tests/names.txt writes it: "episode: Show S1E5", "movie: Film (2024)", "video: Clip".
    public static string Describe(Parsed p) => $"{p.Kind.ToString().ToLowerInvariant()}: {p.Title}"
        + (p.Kind == Kind.Episode ? $" S{p.Season ?? 1}E{p.Episode ?? 0}" : p.Year is { } y ? $" ({y})" : "");

    /// Parses the file name; if that gives nothing useful, tries the release-named parent folder.
    public static Parsed Parse(string path, IEnumerable<string> roots)
    {
        var p = ParseName(System.IO.Path.GetFileNameWithoutExtension(path));
        if (p.Kind != Kind.Video) return p;
        var parent = System.IO.Path.GetDirectoryName(path) ?? "";
        if (!roots.Any(r => System.IO.Path.GetFullPath(r).TrimEnd(System.IO.Path.DirectorySeparatorChar) == System.IO.Path.GetFullPath(parent).TrimEnd(System.IO.Path.DirectorySeparatorChar)))
        {
            var f = ParseName(System.IO.Path.GetFileName(parent));
            if (f.Kind == Kind.Movie) return f;
        }
        return p;
    }
}
