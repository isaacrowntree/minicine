using System.Collections.Concurrent;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Minicine;

public sealed class Settings
{
    public List<string> Roots { get; set; } = [];
    public bool AutoplayNext { get; set; } = true;
    public string? PlayerPath { get; set; }      // override: any mpv-compatible player (mpv, mpv.net)
    public List<string> TvAddresses { get; set; } = [];   // TVs added by address, for Play on TV (networks/VPNs that block discovery)
    public bool BannerTrailers { get; set; } = true;      // the banner (and a title's page) fade into the muted trailer
    public bool ApiEnabled { get; set; }                  // the local API (Api.cs); off until turned on in Settings
}

/// Scans folders, probes files, groups shows, fetches artwork, keeps watched/track state. Mirrors macos/Sources/Minicine/Library.swift.
public sealed class Library
{
    public static readonly HashSet<string> VideoExt = new(StringComparer.OrdinalIgnoreCase) { ".mkv", ".mp4", ".m4v", ".mov", ".avi", ".webm", ".ts", ".m2ts", ".wmv", ".flv" };
    const double MinSeconds = 30;
    public const int MetaVersion = 7;

    sealed class CacheFile { public Dictionary<string, Probe> Probes { get; set; } = []; public Dictionary<string, Meta?> Meta { get; set; } = []; }
    sealed class StateFile
    {
        public Dictionary<string, double> Played { get; set; } = [];
        public Dictionary<string, double> Watched { get; set; } = [];
        public Dictionary<string, TrackRule> RulesByPattern { get; set; } = [];
        public Dictionary<string, TrackRule> RulesByShow { get; set; } = [];
    }

    public static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    readonly SynchronizationContext? ui = SynchronizationContext.Current;
    readonly object gate = new();
    CacheFile cache = new();
    StateFile state = new();
    readonly List<FileSystemWatcher> watchers = [];
    CancellationTokenSource? debounce;
    bool rescanPending, metaRunning;

    public Settings Settings { get; private set; } = new();
    public IReadOnlyList<Item> Items { get; private set; } = [];
    public IReadOnlyList<Title> Titles { get; private set; } = [];
    public bool Scanning { get; private set; }
    public bool Loaded { get; private set; }
    public string? Toast { get; private set; }
    public Player Player { get; }
    public Casting Casting { get; }
    /// The local API (api/openapi.json), when turned on in Settings.
    public ApiServer Api { get; }

    /// Raised (on the UI thread, if there was one when the library was created) whenever anything visible changes.
    public event Action? Changed;
    /// Asks the UI to show something (from a minicine:// link or the local API): ("open", title id) or ("search", text).
    public event Action<string, string>? Command;
    internal void SendCommand(string kind, string arg) => Post(() => Command?.Invoke(kind, arg));
    /// Raised when the player window closes, so the UI can bring itself forward.
    public event Action? PlayerClosed;

    public Library()
    {
        Settings = Load<Settings>(Paths.Settings) ?? new Settings();
        // Folders are the user's choice (Settings / the empty screen); none are assumed.
        var env = Environment.GetEnvironmentVariable("MINICINE_DIRS");
        if (env is { Length: > 0 }) envRoots = env.Split(Path.PathSeparator).ToList();   // this run only, never saved
        cache = Load<CacheFile>(Paths.Cache) ?? new();
        state = Load<StateFile>(Paths.State) ?? new();
        Player = new Player(this);
        Casting = new Casting(this);
        Api = new ApiServer(this);
    }

    /// Turns the local API on or off (and saves it).
    public void SetApiEnabled(bool on) { Settings.ApiEnabled = on; SaveSettings(); Api.Apply(); Notify(); }

    public async Task StartAsync()
    {
        await ScanAsync();
        StartWatching();
        Player.Reattach();
        Api.Apply();
    }

    internal void Post(Action a) { if (ui is null) a(); else ui.Post(_ => a(), null); }
    void Notify() => Post(() => Changed?.Invoke());
    internal void Touch() => Notify();
    internal void NotifyPlayerClosed() => Post(() => PlayerClosed?.Invoke());

    static T? Load<T>(string path) where T : class
    {
        try { return File.Exists(path) ? JsonSerializer.Deserialize<T>(File.ReadAllText(path), Json) : null; } catch { return null; }
    }
    static void Save<T>(string path, T value)
    {
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(value, Json));
        File.Move(tmp, path, true);
    }
    void SaveCache() { lock (gate) Save(Paths.Cache, cache); }
    void SaveState() { lock (gate) Save(Paths.State, state); }
    public void SaveSettings() => Save(Paths.Settings, Settings);

    List<string>? envRoots;
    /// The folders being scanned: MINICINE_DIRS for this run if set, else the saved ones.
    public IReadOnlyList<string> Roots => envRoots ?? Settings.Roots;

    public void SetRoots(List<string> roots)
    {
        envRoots = null;
        Settings.Roots = roots;
        SaveSettings();
        StartWatching();
        _ = ScanAsync();
    }

    public static string IdFor(string path) => Util.Md5(path)[..16];

    // ---------- scanning ----------

    sealed record FileEntry(string Path, long Size, long Mtime, DateTime Created) { public string Key => $"{Path}|{Size}|{Mtime}"; }

    public async Task ScanAsync()
    {
        lock (gate) { if (Scanning) { rescanPending = true; return; } Scanning = true; }
        Notify();
        var roots = Roots.ToList();
        var files = await Task.Run(() => Walk(roots));
        var missing = files.Where(f => !cache.Probes.TryGetValue(f.Key, out var p) || p.Tracks is null).ToList();
        var probed = new ConcurrentDictionary<string, Probe>();
        await Parallel.ForEachAsync(missing, new ParallelOptions { MaxDegreeOfParallelism = 4 }, async (f, _) =>
        {
            if (await ProbeAsync(f.Path) is { } p) probed[f.Key] = p;
        });
        lock (gate) foreach (var (k, p) in probed) cache.Probes[k] = p;

        var items = new List<Item>();
        var playable = files.Select(f => (f, p: cache.Probes.GetValueOrDefault(f.Key))).Where(x => x.p is { } p && p.Duration >= MinSeconds).ToList();
        var names = Parser.ParseAll(playable.Select(x => (x.f.Path, x.p!.Duration)).ToList(), roots);
        foreach (var ((f, p0), parsed) in playable.Zip(names))
        {
            var p = p0!;
            var kind = parsed.Kind == Kind.Movie && parsed.Year is null && p.Duration < 40 * 60 ? Kind.Video : parsed.Kind;
            var id = IdFor(f.Path);
            items.Add(new Item
            {
                Id = id, Path = f.Path, Title = parsed.Title, Year = parsed.Year, Season = parsed.Season, Episode = parsed.Episode, Kind = kind,
                Probe = p, Size = f.Size, Added = f.Created, Resume = ResumeFor(f.Path), LastPlayed = PlayedDate(id), Watched = state.Watched.ContainsKey(id),
            });
        }
        Items = items;
        Rebuild();
        SaveCache();
        Loaded = true;
        bool again;
        lock (gate) { Scanning = false; again = rescanPending; rescanPending = false; }
        Notify();
        if (again) await ScanAsync(); else await FetchMetaAsync();
    }

    static List<FileEntry> Walk(List<string> roots)
    {
        var skip = new System.Text.RegularExpressions.Regex(@"^(node_modules|\.git|\.Trash.*|\$RECYCLE\.BIN)$|\.(app|rtfd|photoslibrary|fcpbundle|imovielibrary|tvlibrary)$",
            System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        var outList = new List<FileEntry>();
        void Go(string dir, int depth)
        {
            if (depth > 5) return;
            IEnumerable<string> entries;
            try { entries = Directory.EnumerateFileSystemEntries(dir); } catch { return; }
            foreach (var e in entries)
            {
                var name = System.IO.Path.GetFileName(e);
                if (name.StartsWith('.')) continue;
                FileSystemInfo info = Directory.Exists(e) ? new DirectoryInfo(e) : new FileInfo(e);
                if (info.Attributes.HasFlag(FileAttributes.Hidden) || info.Attributes.HasFlag(FileAttributes.System)) continue;
                if (info is DirectoryInfo) { if (!skip.IsMatch(name)) Go(e, depth + 1); continue; }
                if (!VideoExt.Contains(System.IO.Path.GetExtension(name)) || Parser.Sample.IsMatch(name)) continue;
                var fi = (FileInfo)info;
                outList.Add(new FileEntry(e, fi.Length, new DateTimeOffset(fi.LastWriteTimeUtc).ToUnixTimeSeconds(), fi.CreationTimeUtc));
            }
        }
        foreach (var r in roots) if (Directory.Exists(r)) Go(r, 0);
        return outList;
    }

    public static async Task<Probe?> ProbeAsync(string path)
    {
        var ff = Tools.Find("ffprobe");
        if (ff is null) return null;
        var (json, _) = await Tools.Run(ff, ["-v", "error", "-show_streams", "-show_format", "-of", "json", path]);
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var streams = root.GetProperty("streams").EnumerateArray().ToList();
            static string S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
            static int Int(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt32() : 0;
            static int Disp(JsonElement e, string k) => e.TryGetProperty("disposition", out var d) ? Int(d, k) : 0;
            static string Tag(JsonElement e, string k) => e.TryGetProperty("tags", out var t) ? S(t, k) : "";
            var v = streams.FirstOrDefault(s => S(s, "codec_type") == "video" && Disp(s, "attached_pic") == 0);
            if (v.ValueKind != JsonValueKind.Object) return null;
            var audio = streams.Where(s => S(s, "codec_type") == "audio").ToList();
            var dv = (v.TryGetProperty("side_data_list", out var side) && side.EnumerateArray().Any(d =>
                         System.Text.RegularExpressions.Regex.IsMatch(S(d, "side_data_type"), "dovi|dolby vision", System.Text.RegularExpressions.RegexOptions.IgnoreCase)))
                     || S(v, "codec_tag_string").StartsWith("dvh", StringComparison.OrdinalIgnoreCase);
            var trc = S(v, "color_transfer"); var pix = S(v, "pix_fmt");
            var depth = int.TryParse(S(v, "bits_per_raw_sample"), out var bd) ? bd : pix.Contains("12") ? 12 : pix.Contains("10") ? 10 : 8;
            var fmt = root.TryGetProperty("format", out var f) ? f : default;
            double dur = double.TryParse(fmt.ValueKind == JsonValueKind.Object ? S(fmt, "duration") : "", System.Globalization.CultureInfo.InvariantCulture, out var d1) ? d1
                : double.TryParse(S(v, "duration"), System.Globalization.CultureInfo.InvariantCulture, out var d2) ? d2 : 0;
            var tracks = new List<Track>();
            foreach (var (type, code) in new[] { ("audio", "audio"), ("subtitle", "sub") })
            {
                var n = 0;
                foreach (var st in streams.Where(s => S(s, "codec_type") == type))
                    tracks.Add(new Track
                    {
                        Type = code, N = ++n, Lang = Tag(st, "language"), Title = Tag(st, "title").Trim(), Codec = S(st, "codec_name"),
                        Channels = Int(st, "channels"), IsDefault = Disp(st, "default") == 1, Forced = Disp(st, "forced") == 1,
                    });
            }
            return new Probe
            {
                Duration = dur, Width = Int(v, "width"), Height = Int(v, "height"), Codec = S(v, "codec_name"), BitDepth = depth,
                Hdr = dv ? "DV" : trc == "smpte2084" ? "HDR10" : trc == "arib-std-b67" ? "HLG" : "",
                Channels = audio.Select(a => Int(a, "channels")).DefaultIfEmpty(0).Max(),
                AudioLangs = audio.Select(a => Tag(a, "language")).Where(l => l.Length > 0).Distinct().ToList(),
                Subs = streams.Count(s => S(s, "codec_type") == "subtitle"),
                Tracks = tracks,
            };
        }
        catch { return null; }
    }

    /// mpv keeps resume points in <watch-later-directory>/<MD5(path) uppercased>, with a `start=` line.
    public static double ResumeFor(string path)
    {
        var f = System.IO.Path.Combine(Paths.WatchLater, Util.Md5(path).ToUpperInvariant());
        try
        {
            foreach (var line in File.ReadLines(f))
                if (line.StartsWith("start=", StringComparison.Ordinal) &&
                    double.TryParse(line[6..], System.Globalization.CultureInfo.InvariantCulture, out var s)) return s;
        }
        catch { }
        return 0;
    }

    /// Writes the player's resume point for a file (see `ResumeFor`), keeping whatever else the player stored there.
    public static void SetResume(string path, double t)
    {
        var f = System.IO.Path.Combine(Paths.WatchLater, Util.Md5(path).ToUpperInvariant());
        try
        {
            var lines = File.Exists(f) ? File.ReadAllLines(f).Where(l => !l.StartsWith("start=", StringComparison.Ordinal)).ToList() : [];
            if (t > 1) lines.Insert(0, "start=" + t.ToString("F6", System.Globalization.CultureInfo.InvariantCulture));
            if (lines.Count == 0) { File.Delete(f); return; }
            Directory.CreateDirectory(Paths.WatchLater);
            File.WriteAllText(f, string.Join("\n", lines) + "\n");
        }
        catch { }
    }

    DateTime? PlayedDate(string id) => state.Played.TryGetValue(id, out var ms) ? DateTimeOffset.FromUnixTimeMilliseconds((long)ms).UtcDateTime : null;

    public void RefreshResume()
    {
        if (!Loaded) return;
        foreach (var i in Items) { i.Resume = ResumeFor(i.Path); i.LastPlayed = PlayedDate(i.Id); i.Watched = state.Watched.ContainsKey(i.Id); }
        Rebuild();
        Notify();
    }

    void Rebuild()
    {
        var shows = new Dictionary<string, Title>();
        var list = new List<Title>();
        foreach (var it in Items)
        {
            if (it.ShowKey is { } key)
            {
                if (!shows.TryGetValue(key, out var s))
                {
                    s = new Title { Id = "show:" + key, Type = TitleType.Show, Name = it.Title, Item = it, Meta = MetaFor(it), Added = it.Added };
                    shows[key] = s; list.Add(s);
                }
                s.Episodes.Add(it);
            }
            else list.Add(new Title { Id = it.Id, Type = it.Kind == Kind.Movie ? TitleType.Movie : TitleType.Video, Name = it.Title, Item = it, Meta = MetaFor(it), Added = it.Added, Played = it.LastPlayed });
        }
        foreach (var s in shows.Values)
        {
            s.Episodes.Sort((a, b) => (SeasonOrder(a.Season), a.Episode ?? 0).CompareTo((SeasonOrder(b.Season), b.Episode ?? 0)));
            s.Added = s.Episodes.Max(e => e.Added);
            s.Played = s.Episodes.Max(e => e.LastPlayed);
            s.Item = NextEpisode(s.Episodes);
        }
        Titles = list;
    }

    /// Specials (season 0) come after the seasons, so a show starts at S1 E1.
    public static int SeasonOrder(int? s) => s == 0 ? 1000 : s ?? 1;

    /// For a show's lookup: the highest episode number you have in each season.
    public static Dictionary<int, int> Have(IEnumerable<Item> items, string? key)
    {
        var have = new Dictionary<int, int>();
        if (key is null) return have;
        foreach (var it in items.Where(i => i.ShowKey == key)) have[it.Season ?? 1] = Math.Max(have.GetValueOrDefault(it.Season ?? 1), it.Episode ?? 0);
        return have;
    }

    public static Item NextEpisode(List<Item> eps)
    {
        // Follow the episode played last: resume it if it's unfinished, else the next unwatched one after it. (Taking the
        // latest *unfinished* episode instead let an old one started by mistake win over the ones finished since.)
        var last = eps.Where(e => e.LastPlayed is not null).OrderByDescending(e => e.LastPlayed).FirstOrDefault();
        if (last is not null)
        {
            if (last.InProgress) return last;
            var next = eps.Skip(eps.IndexOf(last) + 1).FirstOrDefault(e => !e.Watched);
            if (next is not null) return next;
        }
        var i = eps.FindLastIndex(e => e.Watched || e.LastPlayed is not null);
        if (i >= 0) return eps.Skip(i + 1).FirstOrDefault(e => !e.Watched) ?? eps[i];
        return eps.FirstOrDefault(e => !e.Watched) ?? eps[0];
    }

    Meta? MetaFor(Item it) { lock (gate) return cache.Meta.TryGetValue(it.MetaKey, out var m) ? m : null; }

    /// Rows for the home screen.
    public IReadOnlyList<(string Name, IReadOnlyList<Title> Titles)> HomeRows()
    {
        var all = Titles;
        var cont = all.Where(t => t.Item.InProgress || (t.Type == TitleType.Show && t.Played is not null && !t.Item.Watched && t.Episodes.Any(e => e.Watched)))
            .OrderByDescending(t => t.Played ?? DateTime.MinValue).ToList();
        var recent = all.Where(t => t.Type != TitleType.Video).OrderByDescending(t => t.Added).ToList();
        var fancy = recent.Where(t => t.Item.Fancy).ToList();
        var rows = new List<(string Name, IReadOnlyList<Title> Titles)>
        {
            ("Continue watching", cont), ("Recently added", recent.Take(20).ToList()),
            ("Shows", recent.Where(t => t.Type == TitleType.Show).ToList()), ("Movies", recent.Where(t => t.Type == TitleType.Movie).ToList()),
            ("4K & HDR", fancy.Count >= 2 ? fancy : []),
        };
        rows.AddRange(GenreRows(recent, 5));
        rows.Add(("Other videos", all.Where(t => t.Type == TitleType.Video).OrderByDescending(t => t.Added).ToList()));
        return rows.Where(r => r.Titles.Count > 0).ToList();
    }

    public Title? Hero() =>
        HomeRows().FirstOrDefault(r => r.Name == "Continue watching").Titles?.FirstOrDefault()
        ?? Titles.Where(t => t.Type != TitleType.Video).OrderByDescending(t => t.Added).FirstOrDefault() ?? Titles.FirstOrDefault();

    /// Rows by genre (from Cinemeta), most titles first, best rated first within each. A genre needs two titles, and
    /// one that every title shares tells you nothing.
    public static IReadOnlyList<(string Name, IReadOnlyList<Title> Titles)> GenreRows(IReadOnlyList<Title> list, int max) =>
        list.SelectMany(t => (t.Meta?.Genres ?? []).Select(g => (g, t)))
            .GroupBy(x => x.g, x => x.t)
            .Where(g => g.Count() >= 2 && g.Count() < list.Count)
            .OrderByDescending(g => g.Count()).ThenBy(g => g.Key, StringComparer.Ordinal)
            .Take(max)
            .Select(g => (g.Key, (IReadOnlyList<Title>)g.OrderByDescending(t => t.Meta?.Rating ?? 0).ToList()))
            .ToList();

    /// The Movies / Shows / Other videos pages: genre rows when there are enough titles for them to help (at least six),
    /// then everything as a grid. `Grid` marks the last section.
    public IReadOnlyList<(string Name, IReadOnlyList<Title> Titles, bool Grid)> TabRows(TitleType type)
    {
        var list = Titles.Where(t => t.Type == type).OrderByDescending(t => t.Added).ToList();
        var genres = list.Count >= 6 ? GenreRows(list, 8) : [];
        var label = type switch { TitleType.Movie => "Movies", TitleType.Show => "Shows", _ => "Other videos" };
        return [.. genres.Select(g => (g.Name, g.Titles, false)), (genres.Count == 0 ? label : $"All {label.ToLowerInvariant()}", list, true)];
    }

    /// Search matches titles, file names, genres, cast, directors and writers.
    public IReadOnlyList<Title> Search(string q)
    {
        q = q.ToLowerInvariant();
        return Titles.Where(t => string.Join(" ", new[] { t.Name, t.Meta?.Name ?? "", t.Type == TitleType.Show ? "" : System.IO.Path.GetFileName(t.Item.Path) }
                .Concat(t.Meta?.Genres ?? []).Concat(t.Meta?.Cast ?? []).Concat(t.Meta?.Director ?? []).Concat(t.Meta?.Writer ?? []))
            .ToLowerInvariant().Contains(q)).ToList();
    }

    /// The title a spoken or typed name means ("pioneer one", "metropolis"): exact, then prefix, then contains, then
    /// most words in common. Used by minicine:// links and the local API.
    public Title? FindTitle(string text)
    {
        var q = Util.Normalize(text);
        if (q.Length == 0) return null;
        string[] Names(Title t) => [Util.Normalize(t.DisplayTitle), Util.Normalize(t.Name)];
        return Titles.FirstOrDefault(t => Names(t).Contains(q))
            ?? Titles.FirstOrDefault(t => Names(t).Any(n => n.StartsWith(q, StringComparison.Ordinal)))
            ?? Titles.FirstOrDefault(t => Names(t).Any(n => n.Contains(q, StringComparison.Ordinal)))
            ?? Titles.Select(t => (t, n: Names(t).Max(n => n.Split(' ').Intersect(q.Split(' ')).Count())))
                // At least half the words said must match: "no such film" isn't "English Film".
                .Where(x => x.n > 0 && x.n * 2 >= q.Split(' ').Distinct().Count()).OrderByDescending(x => x.n).Select(x => x.t).FirstOrDefault();
    }

    /// What "continue watching" means: the most recently played film in progress or show not finished.
    public Title? ContinueTitle => Titles.Where(t => t.Item.InProgress || (t.Type == TitleType.Show && t.Played is not null && !t.Item.Watched))
        .OrderByDescending(t => t.Played ?? DateTime.MinValue).FirstOrDefault();

    // ---------- actions ----------

    public void Play(Item item, bool fromStart = false)
    {
        MarkPlayed(item);
        ShowToast($"Opening {(item.Kind == Kind.Episode ? $"{item.Title} {item.EpLabel}" : item.Title)}");
        _ = Player.PlayAsync(item, fromStart);
    }

    public void MarkPlayed(Item item)
    {
        state.Played[item.Id] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        item.LastPlayed = DateTime.UtcNow;
        SaveState(); Rebuild(); Notify();
    }

    public Item? ItemAtPath(string path) => Items.FirstOrDefault(i => string.Equals(i.Path, path, Paths.IsWindows ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal));

    public Item? EpisodeAfter(Item item)
    {
        var show = Titles.FirstOrDefault(t => t.Id == "show:" + item.ShowKey);
        var i = show?.Episodes.FindIndex(e => e.Id == item.Id) ?? -1;
        return i >= 0 && i + 1 < show!.Episodes.Count ? show.Episodes[i + 1] : null;
    }

    public bool IsWatched(string id) => state.Watched.ContainsKey(id);

    public void SetWatched(IEnumerable<Item> list, bool on)
    {
        foreach (var it in list)
        {
            if (on) state.Watched[it.Id] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(); else state.Watched.Remove(it.Id);
            it.Watched = on;
        }
        SaveState(); Rebuild(); Notify();
    }

    public void SetLiveResume(string id, double t)
    {
        var it = Items.FirstOrDefault(i => i.Id == id);
        if (it is null || Math.Abs(it.Resume - t) < 5) return;
        it.Resume = t; Rebuild(); Notify();
    }

    /// Your place in something playing on the TV: saved where the player keeps its own, so either can carry on. 0 forgets it.
    public void SavePlace(Item item, double t)
    {
        SetResume(item.Path, t);
        SetLiveResume(item.Id, t);
    }

    public void Reveal(Item item) => Tools.Reveal(item.Path);

    public string TrashDescription(IReadOnlyList<Item> list) =>
        $"{list.Count} file{(list.Count == 1 ? "" : "s")}, {Util.Bytes(list.Sum(i => i.Size))}. You can restore {(list.Count == 1 ? "it" : "them")} from the {(Paths.IsWindows ? "Recycle Bin" : "Trash")}.";

    /// Moves files to the Trash. A release folder (not a library root) goes too once nothing else in it is a video.
    public async Task TrashAsync(IReadOnlyList<Item> list)
    {
        var going = list.Select(i => i.Path).ToHashSet();
        var roots = Roots.Select(r => System.IO.Path.GetFullPath(r).TrimEnd(System.IO.Path.DirectorySeparatorChar)).ToHashSet();
        var targets = new List<string>();
        foreach (var it in list)
        {
            var parent = System.IO.Path.GetDirectoryName(it.Path)!;
            var others = Directory.EnumerateFiles(parent).Any(f => VideoExt.Contains(System.IO.Path.GetExtension(f)) && !going.Contains(f));
            var target = !roots.Contains(System.IO.Path.GetFullPath(parent).TrimEnd(System.IO.Path.DirectorySeparatorChar)) && !others ? parent : it.Path;
            if (!targets.Contains(target)) targets.Add(target);
        }
        var ok = await Tools.Trash(targets);
        ShowToast(ok ? $"Moved {(list.Count == 1 ? list[0].Title : $"{list.Count} files")} to the {(Paths.IsWindows ? "Recycle Bin" : "Trash")}" : "Couldn’t move to the Trash");
        await ScanAsync();
    }

    CancellationTokenSource? toastCts;
    public void ShowToast(string s)
    {
        Toast = s; Notify();
        toastCts?.Cancel();
        var cts = toastCts = new CancellationTokenSource();
        _ = Task.Delay(2400, cts.Token).ContinueWith(t => { if (!t.IsCanceled) { Toast = null; Notify(); } });
    }

    // ---------- audio / subtitle choice ----------

    public TrackChoice TrackChoiceFor(Item item)
    {
        lock (gate)
            return TrackPicker.Choose(item, state.RulesByPattern.GetValueOrDefault(item.TrackSignature),
                item.ShowKey is { } k ? state.RulesByShow.GetValueOrDefault(k) : null);
    }

    public int PatternCount(Item item) { var s = item.TrackSignature; return Items.Count(i => i.TrackSignature == s); }
    public int RememberedPatterns => state.RulesByPattern.Count;

    public void SetTrackRule(Item item, Track? audio, Track? sub, bool subOff)
    {
        var rule = new TrackRule(audio is null ? null : TrackRef.Of(audio), subOff || sub is null ? null : TrackRef.Of(sub), subOff);
        lock (gate)
        {
            state.RulesByPattern[item.TrackSignature] = rule;
            if (item.ShowKey is { } k) state.RulesByShow[k] = rule;
        }
        SaveState(); Notify();
        if (Player.Current?.Id == item.Id) Player.ApplyTracks(TrackChoiceFor(item), item);
    }

    public void ClearTrackRule(Item item)
    {
        lock (gate)
        {
            state.RulesByPattern.Remove(item.TrackSignature);
            if (item.ShowKey is { } k) state.RulesByShow.Remove(k);
        }
        SaveState(); Notify();
        if (Player.Current?.Id == item.Id) Player.ApplyTracks(TrackChoiceFor(item), item);
    }

    public void ForgetTrackRules() { lock (gate) { state.RulesByPattern.Clear(); state.RulesByShow.Clear(); } SaveState(); Notify(); }

    /// Track change made inside the player while it plays: remember it the same way.
    internal void LearnTracks(Item item, int? aid, int? sid)
    {
        var current = TrackChoiceFor(item);
        var a = item.AudioTracks.FirstOrDefault(t => t.N == aid);
        var s = item.SubTracks.FirstOrDefault(t => t.N == sid);
        if (a?.N == current.Audio?.N && s?.N == current.Sub?.N && (sid is null) == current.SubOff) return;
        var rule = new TrackRule(a is null ? (current.Audio is null ? null : TrackRef.Of(current.Audio)) : TrackRef.Of(a), s is null ? null : TrackRef.Of(s), sid is null);
        lock (gate)
        {
            state.RulesByPattern[item.TrackSignature] = rule;
            if (item.ShowKey is { } k) state.RulesByShow[k] = rule;
        }
        SaveState(); Notify();
    }

    // ---------- watching folders ----------

    void StartWatching()
    {
        foreach (var w in watchers) w.Dispose();
        watchers.Clear();
        foreach (var r in Roots.Where(Directory.Exists))
        {
            try
            {
                var w = new FileSystemWatcher(r) { IncludeSubdirectories = true, EnableRaisingEvents = true };
                w.Created += (_, _) => ScheduleRescan(); w.Deleted += (_, _) => ScheduleRescan();
                w.Renamed += (_, _) => ScheduleRescan(); w.Changed += (_, e) => { if (VideoExt.Contains(System.IO.Path.GetExtension(e.FullPath))) ScheduleRescan(); };
                watchers.Add(w);
            }
            catch { }
        }
    }

    void ScheduleRescan()
    {
        debounce?.Cancel();
        var cts = debounce = new CancellationTokenSource();
        _ = Task.Delay(3000, cts.Token).ContinueWith(t => { if (!t.IsCanceled) _ = ScanAsync(); });
    }

    // ---------- thumbnails ----------

    static readonly SemaphoreSlim thumbGate = new(2);
    static readonly ConcurrentDictionary<string, Task<string?>> thumbJobs = new();

    /// A frame from inside the video. mpv tone-maps HDR/Dolby Vision (plain ffmpeg looks washed out); ffmpeg is the fallback.
    public static Task<string?> ThumbnailAsync(Item item) => thumbJobs.GetOrAdd(item.Id, _ => MakeThumb(item));

    static async Task<string?> MakeThumb(Item item)
    {
        var outFile = System.IO.Path.Combine(Paths.Thumbs, $"{item.Id}-w1920.jpg");
        if (File.Exists(outFile)) return outFile;
        await thumbGate.WaitAsync();
        try
        {
            if (File.Exists(outFile)) return outFile;
            var at = Math.Max(5, item.Probe.Duration * (item.Kind == Kind.Episode ? 0.3 : 0.18));
            var tmp = Directory.CreateDirectory(System.IO.Path.Combine(Paths.Thumbs, "tmp-" + item.Id)).FullName;
            var inv = System.Globalization.CultureInfo.InvariantCulture;
            if (Tools.Find("mpv") is { } mpv)
                await Tools.Run(mpv, ["--no-config", "--really-quiet", $"--start={at.ToString("0.0", inv)}", "--frames=1", "--sid=no", "--aid=no",
                    "--vo=image", "--vo-image-format=jpg", "--vo-image-jpeg-quality=88", $"--vo-image-outdir={tmp}", "--vf=scale=1920:-2", item.Path], 90_000);
            var f = System.IO.Path.Combine(tmp, "00000001.jpg");
            if (File.Exists(f)) File.Move(f, outFile, true);
            else if (Tools.Find("ffmpeg") is { } ff)
                foreach (var t in new[] { at, 3 })
                {
                    await Tools.Run(ff, ["-v", "error", "-y", "-ss", t.ToString("0.0", inv), "-i", item.Path, "-frames:v", "1", "-update", "1",
                        "-vf", "scale=1920:-2:out_range=full,format=yuvj420p", "-q:v", "3", outFile], 90_000);
                    if (File.Exists(outFile)) break;
                }
            try { Directory.Delete(tmp, true); } catch { }
            return File.Exists(outFile) ? outFile : null;
        }
        finally { thumbGate.Release(); thumbJobs.TryRemove(item.Id, out _); }
    }

    static readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(20) };

    /// Episode still from Cinemeta, cached on disk.
    public static async Task<string?> StillAsync(string url)
    {
        var f = System.IO.Path.Combine(Paths.Art, $"still-{Util.Md5(url)[..16]}.jpg");
        if (File.Exists(f)) return f;
        try { var d = await http.GetByteArrayAsync(url); if (d.Length > 1000) { await File.WriteAllBytesAsync(f, d); return f; } } catch { }
        return null;
    }

    // ---------- artwork & descriptions (Cinemeta: free, no API key; images via metahub) ----------

    async Task FetchMetaAsync()
    {
        lock (gate) { if (metaRunning) return; metaRunning = true; }
        try
        {
            var seen = new HashSet<string>();
            foreach (var it in Items.Where(i => i.Kind != Kind.Video).ToList())
            {
                var k = it.MetaKey;
                if (!seen.Add(k)) continue;
                lock (gate) if (cache.Meta.TryGetValue(k, out var existing) && (existing is null || existing.Version >= MetaVersion)) continue;
                try
                {
                    var m = await CinemetaAsync(it.Title, it.Year, it.Kind == Kind.Episode, Util.Md5(k)[..12], Have(Items, it.ShowKey));
                    lock (gate) cache.Meta[k] = m;
                    SaveCache(); Rebuild(); Notify();
                    await PrefetchStillsAsync(it, m);
                }
                catch { /* network trouble: retry on the next scan */ }
            }
            // Shows looked up earlier: make sure their episode stills are on disk too (offline-ready).
            foreach (var t in Titles.Where(t => t.Type == TitleType.Show).ToList()) await PrefetchStillsAsync(t.Item, t.Meta);
        }
        finally { lock (gate) metaRunning = false; }
    }

    /// Downloads the stills for the episodes you have, so a show's page works offline even if never opened.
    async Task PrefetchStillsAsync(Item it, Meta? m)
    {
        if (it.ShowKey is not { } key || m?.Episodes is null) return;
        var have = Items.Where(i => i.ShowKey == key).Select(i => (i.Season ?? 1, i.Episode ?? 0)).ToHashSet();
        foreach (var e in m.Episodes.Where(e => have.Contains((e.Season, e.Episode)) && e.Still is not null))
            await StillAsync(e.Still!);
    }

    /// `have`: for a show, the highest episode number you have in each season. A search result whose episode list stops
    /// short of them (the OVA when you have the series, say) gives way to the next likely one.
    public static async Task<Meta?> CinemetaAsync(string title, int? year, bool series, string name, Dictionary<int, int>? have = null)
    {
        var type = series ? "series" : "movie";
        using var search = JsonDocument.Parse(await http.GetStringAsync($"https://v3-cinemeta.strem.io/catalog/{type}/top/search={Uri.EscapeDataString(title)}.json"));
        var results = search.RootElement.TryGetProperty("metas", out var ms) ? ms.EnumerateArray().ToList() : [];
        static string S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? Util.Text(v.GetString()!) : "";
        var ranked = RankMatches(results.Select(r => (S(r, "name"), int.TryParse(S(r, "releaseInfo").AsSpan(0, Math.Min(4, S(r, "releaseInfo").Length)), out var ry) ? (int?)ry : null)).ToList(), title, year, series);
        var needed = (have ?? []).Where(kv => kv.Key > 0).ToDictionary();
        string imdb = "";
        JsonElement d = default;
        var tries = 0;
        foreach (var i in ranked.Take(series && needed.Count > 0 ? 3 : 1))
        {
            var cid = S(results[i], "imdb_id") is { Length: > 0 } x ? x : S(results[i], "id");
            if (cid.Length == 0) continue;
            using var detailDoc = JsonDocument.Parse(await http.GetStringAsync($"https://v3-cinemeta.strem.io/meta/{type}/{cid}.json"));
            var dd = detailDoc.RootElement.TryGetProperty("meta", out var dm) ? dm.Clone() : results[i].Clone();
            if (tries++ == 0 || imdb.Length == 0) { imdb = cid; d = dd; }
            if (needed.Count == 0 || Covers(dd, needed)) { imdb = cid; d = dd; break; }
        }
        if (imdb.Length == 0) return null;
        static List<string>? L(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Array
            ? v.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => Util.Text(x.GetString()!)).ToList() : null;
        static int? Num(JsonElement e, string k) => e.TryGetProperty(k, out var v)
            ? v.ValueKind == JsonValueKind.Number ? v.GetInt32() : int.TryParse(v.GetString(), out var n) ? n : null : null;
        static string? T(JsonElement e, string k) => S(e, k).Trim() is { Length: > 0 } t ? t : null;
        static List<string>? Ids(JsonElement e, string k, string field) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Array
            ? v.EnumerateArray().Select(x => S(x, field)).Where(x => x.Length > 0).ToList() is { Count: > 0 } l ? l : null : null;
        List<EpisodeMeta>? eps = null;
        if (series && d.TryGetProperty("videos", out var videos))
            eps = videos.EnumerateArray().Select(v =>
            {
                var s = Num(v, "season"); var e = Num(v, "episode") ?? Num(v, "number");
                if (s is null or < 0 || e is null) return null;
                var ov = (S(v, "overview") is { Length: > 0 } o ? o : S(v, "description")).Trim();
                var aired = S(v, "firstAired") is { Length: > 0 } fa ? fa : S(v, "released") is { Length: > 0 } rl ? rl : null;
                double? rating = v.TryGetProperty("rating", out var rv) ? rv.ValueKind == JsonValueKind.Number ? rv.GetDouble()
                    : double.TryParse(rv.ValueKind == JsonValueKind.String ? rv.GetString() : null, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var r) ? r : null : null;
                return new EpisodeMeta(s.Value, e.Value, (S(v, "name") is { Length: > 0 } nm ? nm : S(v, "title")).Trim(), ov.Length > 0 ? ov : null, S(v, "thumbnail") is { Length: > 0 } th ? th : null, aired, rating);
            }).Where(x => x is not null).Select(x => x!).ToList();
        return new Meta
        {
            ImdbId = imdb, Name = S(d, "name"), Year = int.TryParse((S(d, "releaseInfo") is { Length: > 0 } ri ? ri : S(d, "year")).AsSpan(0, Math.Min(4, (S(d, "releaseInfo") is { Length: > 0 } ri2 ? ri2 : S(d, "year")).Length)), out var y) ? y : null,
            Overview = S(d, "description") is { Length: > 0 } desc ? desc : null,
            Rating = double.TryParse(S(d, "imdbRating"), System.Globalization.CultureInfo.InvariantCulture, out var rt) ? rt : null,
            Genres = L(d, "genres") ?? L(d, "genre"), Cast = L(d, "cast"), Director = L(d, "director"), Episodes = eps, Version = MetaVersion,
            Writer = L(d, "writer")?.Where(w => w.Length > 0).ToList() is { Count: > 0 } wr ? wr : null,
            Country = T(d, "country"), Awards = T(d, "awards"), Status = T(d, "status"), Runtime = T(d, "runtime"), Released = T(d, "released"),
            Trailers = Ids(d, "trailers", "source") ?? Ids(d, "trailerStreams", "ytId"),
            Backdrop = await SaveImage($"https://images.metahub.space/background/large/{imdb}/img", $"{name}-b.jpg"),
            Poster = await SaveImage($"https://images.metahub.space/poster/medium/{imdb}/img", $"{name}-p.jpg"),
            Logo = await SaveImage($"https://images.metahub.space/logo/medium/{imdb}/img", $"{name}-l.png"),
        };
    }

    /// Which search result (if any) is really this title. Mirrors Library.chooseMatch in LibraryCore.swift.
    public static int? ChooseMatch(IReadOnlyList<(string Name, int? Year)> results, string title, int? year, bool series)
        => RankMatches(results, title, year, series) is { Count: > 0 } r ? r[0] : null;

    /// Words that make a search result a different release of the same story: "Kiss x Sis OVA", "… The Movie".
    static readonly HashSet<string> OtherRelease = ["ova", "ovas", "oav", "oad", "ona", "movie", "film", "special", "specials", "recap", "gekijouban"];

    /// The search results that could be this title, likeliest first. With a year, the year must match (±1). Without one,
    /// a film's name must mostly match; a show keeps every result, because Cinemeta also searches alternate titles
    /// (a romanised anime name finds its English title). Then: an exact name first, and a result that is (or isn't) an
    /// OVA / film / special when the title isn't (or is) goes last; otherwise Cinemeta's order. Mirrors rankMatches in LibraryCore.swift.
    public static List<int> RankMatches(IReadOnlyList<(string Name, int? Year)> results, string title, int? year, bool series)
    {
        static HashSet<string> Words(string s) => Util.Normalize(s).Split(' ', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
        var want = Words(title);
        var wantName = Util.Normalize(title);
        double Similarity(int i) { var got = Words(results[i].Name); return want.Intersect(got).Count() / (double)Math.Max(1, want.Union(got).Count()); }
        var idx = Enumerable.Range(0, results.Count);
        if (year is { } y) idx = idx.Where(i => results[i].Year is { } ry && Math.Abs(ry - y) <= 1);
        else if (!series) idx = idx.Where(i => Similarity(i) > 0.6);
        double Score(int i)
        {
            var got = Words(results[i].Name);
            var diff = new HashSet<string>(got); diff.SymmetricExceptWith(want); diff.IntersectWith(OtherRelease);
            return (Util.Normalize(results[i].Name) == wantName ? 2 : 0) - diff.Count - 0.01 * i;
        }
        return idx.OrderByDescending(Score).ToList();
    }

    /// Whether a show's Cinemeta entry has the episodes you have (season → highest episode number).
    static bool Covers(JsonElement detail, Dictionary<int, int> have)
    {
        static int? Num(JsonElement e, string k) => e.TryGetProperty(k, out var v)
            ? v.ValueKind == JsonValueKind.Number ? v.GetInt32() : int.TryParse(v.ValueKind == JsonValueKind.String ? v.GetString() : null, out var n) ? n : null : null;
        var top = new Dictionary<int, int>();
        if (detail.TryGetProperty("videos", out var videos) && videos.ValueKind == JsonValueKind.Array)
            foreach (var v in videos.EnumerateArray())
                if (Num(v, "season") is { } s && (Num(v, "episode") ?? Num(v, "number")) is { } e) top[s] = Math.Max(top.GetValueOrDefault(s), e);
        return have.All(kv => top.GetValueOrDefault(kv.Key) >= kv.Value);
    }

    static async Task<string?> SaveImage(string url, string file)
    {
        var dest = System.IO.Path.Combine(Paths.Art, file);
        if (File.Exists(dest)) return file;
        try { var d = await http.GetByteArrayAsync(url); if (d.Length > 1000) { await File.WriteAllBytesAsync(dest, d); return file; } } catch { }
        return null;
    }
}
