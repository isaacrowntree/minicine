using Minicine;

// minicine-cli --dump-tracks [folder]   prints each file's tracks and what Minicine would pick (same output as `Minicine --dump-tracks` on macOS)
// minicine-cli --check-names tests/names.txt   checks how file names are read (same file as `Minicine --check-names` on macOS)
// minicine-cli --list [folder]          prints the library as Minicine groups it
// minicine-cli --driver                 integration-test driver (JSON lines on stdin/stdout; tests/integration/PROTOCOL.md)
// minicine-cli play pioneer one …        the minicine command (shipped on Windows as minicine.com; `minicine help` lists the commands)
if (MinicineCommand.IsCommand(args)) return MinicineCommand.Run(args);
if (args.FirstOrDefault() == "--driver") return Driver.Run();
var folder = args.Length > 1 ? args[1] : Paths.DefaultDownloads();
switch (args.FirstOrDefault())
{
    case "--dump-tracks":
        foreach (var f in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories).Where(f => Library.VideoExt.Contains(Path.GetExtension(f))))
        {
            if (await Library.ProbeAsync(f) is not { Duration: >= 30 } p) continue;
            var parsed = Parser.Parse(f, [folder]);
            var item = new Item { Id = "", Path = f, Title = parsed.Title, Year = parsed.Year, Season = parsed.Season, Episode = parsed.Episode, Kind = parsed.Kind, Probe = p };
            var c = TrackPicker.Choose(item, null, null);
            Console.WriteLine($"\n== {Path.GetFileName(f)}");
            foreach (var t in item.AudioTracks) Console.WriteLine($"   A{t.N} {t.Label}{(t.N == c.Audio?.N ? "   <== audio" : "")}");
            foreach (var t in item.SubTracks) Console.WriteLine($"   S{t.N} {t.Label}{(t.N == c.Sub?.N ? "   <== subs" : "")}");
            Console.WriteLine($"   -> {char.ToLowerInvariant(c.Source.ToString()[0])}{c.Source.ToString()[1..]}: {c.Note}");
        }
        break;
    case "--check-names":
    {
        // tests/names.txt: made-up files and how they must be read (the Mac's `Minicine --check-names` reads the same file).
        var root = Path.GetFullPath("/library");
        var cases = File.ReadAllLines(folder).Where(l => l.Trim().Length > 0 && !l.StartsWith('#')).Select(l => l.Split('\t')).ToList();
        var files = cases.Select(c => (Path.Combine(root, c[0].Replace('/', Path.DirectorySeparatorChar)), double.Parse(c[1], System.Globalization.CultureInfo.InvariantCulture) * 60)).ToList();
        var bad = 0;
        foreach (var (c, p0) in cases.Zip(Parser.ParseAll(files, [root])))
        {
            var p = p0.Kind == Kind.Movie && p0.Year is null && double.Parse(c[1], System.Globalization.CultureInfo.InvariantCulture) < 40 ? p0 with { Kind = Kind.Video } : p0;
            if (Parser.Describe(p) != c[2]) { bad++; Console.WriteLine($"FAIL {c[0]}\n  expected {c[2]}\n  got      {Parser.Describe(p)}"); }
        }
        Console.WriteLine(bad == 0 ? $"names: all {cases.Count} read as expected" : $"names: {bad} of {cases.Count} wrong");
        return bad == 0 ? 0 : 1;
    }
    case "--list":
        Environment.SetEnvironmentVariable("MINICINE_DIRS", folder);
        var lib = new Library();
        await lib.ScanAsync();
        foreach (var t in lib.Titles)
            Console.WriteLine($"{t.Type,-6} {t.DisplayTitle} {(t.DisplayYear is { } y ? $"({y})" : "")} {(t.Type == TitleType.Show ? $"{t.Episodes.Count} eps" : Util.Duration(t.Item.Probe.Duration))} [{string.Join(", ", t.Item.Badges)}]");
        break;
    default:
        Console.WriteLine("usage: minicine-cli --dump-tracks [folder] | --list [folder] | --driver");
        break;
}
return 0;
