using Minicine;
using Xunit;

public class TrackTests
{
    static Track A(int n, string lang, string title = "", bool def = false) => new() { Type = "audio", N = n, Lang = lang, Title = title, IsDefault = def, Codec = "aac", Channels = 2 };
    static Track S(int n, string lang, string title = "", bool def = false, bool forced = false) => new() { Type = "sub", N = n, Lang = lang, Title = title, IsDefault = def, Forced = forced, Codec = "ass" };
    static Item Make(params Track[] tracks) => new() { Id = "x", Path = "/x.mkv", Title = "Show", Kind = Kind.Episode, Season = 1, Episode = 1, Probe = new Probe { Duration = 1440, Tracks = tracks.ToList() } };

    [Fact]
    public void ReleaseGroupTitlesAreHiddenOnButtons()
    {
        var t = A(1, "jpn", "[GroupB] JAP Stereo (Opus 112Kbps)");
        Assert.Equal("Japanese", t.ShortName([t]));
    }

    [Fact]
    public void MeaningfulTitlesAreKept()
    {
        var t = S(2, "eng", "Full Dialogue");
        Assert.Equal("English · Full Dialogue", t.ShortName([t]));
    }

    [Fact]
    public void LookalikeTracksGetNumbered()
    {
        var a = S(1, "eng"); var b = S(2, "eng");
        Assert.Equal("English (track 2)", b.ShortName([a, b]));
    }

    [Fact]
    public void PatternRuleOverridesTheAnimeDefault()
    {
        // "This pattern sounds better dubbed": English audio + forced subs, remembered for the pattern.
        var item = Make(A(1, "eng", def: true), A(2, "jpn"), S(1, "eng", "Forced", def: true, forced: true), S(2, "eng"));
        Assert.Equal((2, 2), (TrackPicker.Choose(item, null, null).Audio!.N, TrackPicker.Choose(item, null, null).Sub!.N));
        var rule = new TrackRule(TrackRef.Of(item.AudioTracks[0]), TrackRef.Of(item.SubTracks[0]), false);
        var c = TrackPicker.Choose(item, rule, null);
        Assert.Equal((TrackSource.Pattern, 1, 1), (c.Source, c.Audio!.N, c.Sub!.N));
    }

    [Fact]
    public void ShowRuleFindsTracksByLanguageInAnotherRelease()
    {
        var older = Make(A(1, "jpn"), A(2, "eng"), S(1, "eng", "Signs"), S(2, "eng", "Dialogue"));
        var rule = new TrackRule(TrackRef.Of(older.AudioTracks[1]), TrackRef.Of(older.SubTracks[0]), false);
        var newer = Make(A(1, "eng"), A(2, "jpn"), S(1, "eng", "Dialogue"), S(2, "eng", "Signs"));   // different order
        var c = TrackPicker.Choose(newer, null, rule);
        Assert.Equal((TrackSource.Show, 1, 2), (c.Source, c.Audio!.N, c.Sub!.N));
    }

    [Fact]
    public void SameLayoutSameSignature()
    {
        Assert.Equal(Make(A(1, "jpn"), S(1, "eng")).TrackSignature, Make(A(1, "jpn"), S(1, "eng")).TrackSignature);
        Assert.NotEqual(Make(A(1, "jpn"), S(1, "eng")).TrackSignature, Make(A(1, "jpn"), S(1, "eng", forced: true)).TrackSignature);
    }
}

public class MatchTests
{
    [Fact] public void YearMustMatch() => Assert.Null(Library.ChooseMatch([("SinÉl", 2024), ("Single Street", 2019)], "Sintel", 2010, false));
    [Fact] public void YearPicksTheRightRemake() => Assert.Equal(1, Library.ChooseMatch([("Nosferatu", 2024), ("Nosferatu", 1922)], "Nosferatu", 1922, false));
    [Fact] public void FilmWithoutYearNeedsTheName() => Assert.Null(Library.ChooseMatch([("Big Buck Massacre", 2026)], "Big Buck Bunny", null, false));
    [Fact] public void FilmWithoutYearMatchingName() => Assert.Equal(0, Library.ChooseMatch([("Charade", 1963)], "Charade", null, false));
    [Fact] public void ShowPrefersTheSeriesOverItsOva() => Assert.Equal(1, Library.ChooseMatch([("Sister Show OVA", 2011), ("Sister Show", 2010)], "Sister Show", null, true));
    [Fact] public void OvaPrefersTheOva() => Assert.Equal(0, Library.ChooseMatch([("Sister Show OVA", 2011), ("Sister Show", 2010)], "Sister Show OVA", null, true));
    [Fact] public void ExactNameFirst() => Assert.Equal(1, Library.ChooseMatch([("Show Name Returns", 2020), ("Show Name", 2015)], "Show Name", null, true));
    [Fact] public void ShowsTrustAlternateTitles() => Assert.Equal(0, Library.ChooseMatch([("Attack on Titan", 2013)], "Shingeki no Kyojin", null, true));
}

public class TextTests
{
    [Fact] public void DecodesHtmlEntities() => Assert.Equal("Judith O'Dea & Co \"x\"", Util.Text("Judith O&apos;Dea &amp; Co &quot;x&quot;"));
    [Fact] public void LeavesPlainTextAlone() => Assert.Equal("Plain", Util.Text("Plain"));
}

public class ResolvedTests
{
    static Track A(int n, string lang, bool def = false) => new() { Type = "audio", N = n, Lang = lang, IsDefault = def };
    static Track S(int n, string lang, string title = "", bool def = false, bool forced = false) => new() { Type = "sub", N = n, Lang = lang, Title = title, IsDefault = def, Forced = forced };
    static Item Film(params Track[] t) => new() { Id = "f", Path = "/f.mkv", Title = "Film", Kind = Kind.Movie, Probe = new Probe { Duration = 5000, Tracks = t.ToList() } };

    [Fact]
    public void EnglishFilmWithoutDefaultSubsPlaysWithSubtitlesOff()
    {
        var film = Film(A(1, "eng", def: true), S(1, "eng", "English (SRT)"), S(2, "eng", "SDH"));
        var c = TrackPicker.Choose(film, null, null);
        Assert.Equal(TrackSource.FileDefault, c.Source);
        var (a, s) = c.Resolved(film);
        Assert.Equal((1, (Track?)null), (a!.N, s));
    }

    [Fact]
    public void FileDefaultKeepsADefaultForcedTrack()
    {
        var film = Film(A(1, "eng", def: true), S(1, "eng", "Forced", def: true, forced: true), S(2, "eng"));
        var (_, s) = TrackPicker.Choose(film, null, null).Resolved(film);
        Assert.Equal(1, s!.N);
    }
}
