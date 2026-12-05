using System.Text.RegularExpressions;

namespace Minicine;

/// A saved reference to a track: by position (for the exact same pattern) and by language/label (for a show's other releases).
public sealed record TrackRef(int N, string Lang, string Title, bool Forced)
{
    public static TrackRef Of(Track t) => new(t.N, t.Lang, t.Title, t.Forced);

    public Track? Find(IReadOnlyList<Track> tracks, bool samePattern)
    {
        if (samePattern) return tracks.FirstOrDefault(t => t.N == N);
        var l = Lang.ToLowerInvariant(); var ti = Title.ToLowerInvariant();
        return tracks.FirstOrDefault(t => t.Lang.ToLowerInvariant() == l && t.Title.ToLowerInvariant() == ti && t.Forced == Forced)
            ?? (l is "" or "und" ? null : tracks.FirstOrDefault(t => t.Lang.ToLowerInvariant() == l && t.Forced == Forced));
    }
}

public sealed record TrackRule(TrackRef? Audio, TrackRef? Sub, bool SubOff);

public enum TrackSource { Pattern, Show, Auto, Unsure, FileDefault }

public sealed record TrackChoice(Track? Audio, Track? Sub, bool SubOff, TrackSource Source, string Note)
{
    /// The exact tracks to play, as the title's page shows them. "File defaults" becomes the file's default audio
    /// track and its default subtitle track (or none), never "let the player decide".
    public (Track? Audio, Track? Sub) Resolved(Item item)
    {
        var a = Audio ?? item.AudioTracks.FirstOrDefault(t => t.IsDefault) ?? item.AudioTracks.FirstOrDefault();
        if (SubOff) return (a, null);
        return (a, Sub ?? (Source == TrackSource.FileDefault ? item.SubTracks.FirstOrDefault(t => t.IsDefault) : null));
    }

    public string Status(int sameCount) => Source switch
    {
        TrackSource.FileDefault => "File defaults",
        TrackSource.Pattern => sameCount > 1 ? $"Your choice · used for {sameCount} files with these tracks" : "Your choice · used for files with these tracks",
        TrackSource.Show => "Your choice for this show",
        _ => Note,
    };
}

/// Mirrors macos/Sources/Minicine/TrackPicker.swift.
public static class TrackPicker
{
    static readonly Regex SignsSongs = new("sign|song", RegexOptions.IgnoreCase);
    static readonly Regex Sdh = new(@"\b(sdh|cc)\b", RegexOptions.IgnoreCase);
    static readonly Regex Full = new(@"\bfull\b|dialog", RegexOptions.IgnoreCase);

    public static TrackChoice Choose(Item item, TrackRule? pattern, TrackRule? show)
    {
        var A = item.AudioTracks; var S = item.SubTracks;
        if (pattern is not null)
            return new(pattern.Audio?.Find(A, true), pattern.Sub?.Find(S, true), pattern.SubOff, TrackSource.Pattern, "Your choice for this track pattern");
        if (show is not null)
        {
            var a = show.Audio?.Find(A, false); var s = show.Sub?.Find(S, false);
            if ((show.Audio is null || a is not null) && (show.Sub is null || show.SubOff || s is not null))
                return new(a, s, show.SubOff, TrackSource.Show, "Your choice for this show");
        }

        // Anime: Japanese audio + full English subtitles, whatever the file's default flags say.
        // Anything else not in English (or unlabelled): keep the audio, add full English subtitles.
        var jp = A.FirstOrDefault(t => t.IsJapanese);
        var unlabelled = A.Count > 1 && A.Any(t => t.Unlabelled);
        var sub = BestEnglishFull(S);
        if (jp is not null)
        {
            if (sub is not null) return new(jp, sub, false, TrackSource.Auto, "Japanese audio, full English subtitles");
            if (S.Count == 0 || (!S.Any(t => t.IsEnglish) && S.All(t => !t.Unlabelled)))
                return new(jp, null, false, TrackSource.Auto, "Japanese audio (no English subtitles in this file)");
            return new(jp, null, false, TrackSource.Unsure, "Couldn’t tell which subtitles are the full English ones. Pick once and Minicine will remember this pattern.");
        }
        if (unlabelled)
            return new(null, sub, false, TrackSource.Unsure, "Audio tracks aren’t labelled with a language. Pick once and Minicine will remember this pattern.");
        var audio = A.FirstOrDefault(t => t.IsDefault) ?? A.FirstOrDefault();
        if (audio is null || audio.IsEnglish || sub is null) return new(null, null, false, TrackSource.FileDefault, "");
        var lang = audio.Unlabelled ? "Original" : audio.Language;
        return new(null, sub, false, TrackSource.Auto, $"{lang} audio, full English subtitles");
    }

    /// Full English dialogue subtitles: not forced, not signs & songs; "Full"/"Dialogue" preferred.
    public static Track? BestEnglishFull(IReadOnlyList<Track> S)
    {
        var candidates = S.Where(t => t.IsEnglish || (S.Count == 1 && t.Unlabelled)).ToList();
        return candidates
            .Select((t, i) =>
            {
                var sc = 0;
                if (t.Forced || t.Title.Contains("forced", StringComparison.OrdinalIgnoreCase)) sc -= 100;
                if (SignsSongs.IsMatch(t.Title)) sc -= 50;
                if (Full.IsMatch(t.Title)) sc += 20;
                if (Sdh.IsMatch(t.Title)) sc -= 3;
                if (t.IsDefault) sc += 1;
                return (t, sc, i);
            })
            .Where(x => x.sc > -50)
            .OrderByDescending(x => x.sc).ThenBy(x => x.i)
            .Select(x => x.t).FirstOrDefault();
    }
}
