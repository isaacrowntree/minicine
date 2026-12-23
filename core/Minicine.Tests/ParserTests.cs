using Minicine;
using Xunit;

// File names are invented; they copy the shapes of common release names.
public class ParserTests
{
    [Theory]
    [InlineData("[Group] Show Name - 01", "Show Name", 1, 1)]
    [InlineData("[Group] Show Name - 01 V2", "Show Name", 1, 1)]
    [InlineData("[Group] Show Name - S01E05", "Show Name", 1, 5)]
    [InlineData("[Group] Long Show Name with Words - 12 [1080p WEBRip HEVC][MultiSub]", "Long Show Name with Words", 1, 12)]
    [InlineData("Show.Name.S02E10.1080p.WEB.x265", "Show Name", 2, 10)]
    [InlineData("Show Name 1x05", "Show Name", 1, 5)]
    [InlineData("[site.net].The.Show.Of.Things.EP07.[ENG.SUBS].[TAG]", "The Show Of Things", 1, 7)]
    [InlineData("Show Name Ep 12", "Show Name", 1, 12)]
    public void Episodes(string name, string title, int season, int episode)
    {
        var p = Parser.ParseName(name);
        Assert.Equal(Kind.Episode, p.Kind);
        Assert.Equal(title, p.Title);
        Assert.Equal(season, p.Season);
        Assert.Equal(episode, p.Episode);
    }

    [Theory]
    [InlineData("Movie Title (1994) 2160p HDR Upscale", "Movie Title", 1994)]
    [InlineData("Movie.Title.2025.2160p.4K.WEB.x265.10bit.AAC5.1-[GRP]", "Movie Title", 2025)]
    [InlineData("Another.Film.2025.2160p.AMZN.WEB-DL.Hybrid.DV.HDR10+.DDP5.1.Atmos.H265.MP4-GRP", "Another Film", 2025)]
    [InlineData("Film Name (2024) [2160p] [4K] [WEB] [5.1] [GRP]", "Film Name", 2024)]
    public void Movies(string name, string title, int year)
    {
        var p = Parser.ParseName(name);
        Assert.Equal(Kind.Movie, p.Kind);
        Assert.Equal(title, p.Title);
        Assert.Equal(year, p.Year);
    }

    [Fact]
    public void QualityTagsWithoutYearStillGiveATitle()
    {
        var p = Parser.ParseName("Some Movie 2160p WEB-DL");
        Assert.Equal(("Some Movie", Kind.Movie), (p.Title, p.Kind));
    }

    [Theory]
    [InlineData("IMG_0001")]
    [InlineData("Holiday clip")]
    public void PlainNamesAreClips(string name) => Assert.Equal(Kind.Video, Parser.ParseName(name).Kind);

    [Fact]
    public void WeakFileNameFallsBackToReleaseFolder()
    {
        var root = Path.Combine(Path.GetTempPath(), "lib");
        var p = Parser.Parse(Path.Combine(root, "Film Name (2024) [2160p] [WEB]", "abc123.mkv"), [root]);
        Assert.Equal(("Film Name", 2024, Kind.Movie), (p.Title, p.Year, p.Kind));
    }

    [Fact]
    public void EpInsideBracketsIsNotAnEpisode() => Assert.NotEqual(Kind.Episode, Parser.ParseName("[site.net].The.Show.[No.Credits.ED.EP05]").Kind);

    [Fact]
    public void YearLikeEpisodeNumberIsNotAnEpisode() => Assert.NotEqual(Kind.Episode, Parser.ParseName("Show - 2024").Kind);
}
