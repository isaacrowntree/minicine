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
            return new(Clean(m.Groups[1].Value), Season: int.Parse(m.Groups[2].Value), Episode: int.Parse(m.Groups[3].Value), Kind: Kind.Episode);
        m = DashEp.Match(s);
        if (m.Success && m.Groups[1].Value.Trim().Length > 0 && !YearOnly.IsMatch(m.Groups[2].Value))
            return new(Clean(m.Groups[1].Value), Season: 1, Episode: int.Parse(m.Groups[2].Value), Kind: Kind.Episode);
        m = Year.Match(s);
        if (m.Success && m.Groups[1].Value.Trim().Length > 0)
            return new(Clean(m.Groups[1].Value), Year: int.Parse(m.Groups[2].Value), Kind: Kind.Movie);
        var q = Quality.Match(s);
        if (q.Success && q.Index > 0) return new(Clean(s[..q.Index]), Kind: Kind.Movie);
        var c = Clean(s);
        return new(c.Length == 0 ? raw : c, Kind: Kind.Video);
    }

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
