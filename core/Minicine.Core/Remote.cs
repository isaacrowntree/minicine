using System.Net.Sockets;
using System.Text;
using Minicine.Api;

namespace Minicine;

/// The actions behind the local API (api/openapi.json) and minicine:// links, on Windows and Linux. The models and the
/// router are generated (Api.Generated.cs); this is the part each platform writes. Mirrors macos/Sources/Minicine/Remote.swift.
public sealed class MinicineApi(Library lib) : IMinicineApi
{
    static string Platform => OperatingSystem.IsWindows() ? "windows" : OperatingSystem.IsMacOS() ? "macos" : "linux";

    public static ApiTitleSummary Summary(Title t) => new()
    {
        Id = t.Id, Name = t.DisplayTitle,
        Kind = t.Type switch { TitleType.Movie => "movie", TitleType.Show => "show", _ => "video" },
        Year = t.DisplayYear, Rating = t.Meta?.Rating, Genres = t.Meta?.Genres ?? [],
        Watched = t.AllWatched, InProgress = t.Item.InProgress,
        Next = t.Type == TitleType.Show ? t.Item.EpLabel : null, Imdb = t.Meta?.ImdbUrl,
    };

    static string Label(Item i) => i.Kind == Kind.Episode ? $"{i.Title} {i.EpLabel}" : i.Title;
    static ApiResult Fail(string m) => new() { Ok = false, Message = m };

    Title? Find(string? id, string? title) =>
        id is { Length: > 0 } ? lib.Titles.FirstOrDefault(t => t.Id == id) : title is { Length: > 0 } ? lib.FindTitle(title) : null;

    /// The title's item to play: a show's asked-for episode, else its next one.
    static Item? Pick(Title t, int? season, int? episode) =>
        t.Type == TitleType.Show && episode is { } e ? t.Episodes.FirstOrDefault(x => (x.Season ?? 1) == (season ?? 1) && x.Episode == e) : t.Item;

    static string NotFound(string? title) => title is { Length: > 0 } ? $"Nothing called “{title}” in Minicine" : "Say which title (title or id)";

    public Task<ApiStatus> Status()
    {
        var p = lib.Player;
        var c = lib.Casting.Current;
        return Task.FromResult(new ApiStatus
        {
            Version = ApiRouter.Version, Platform = Platform,
            Player = p.Current is { } cur ? new ApiPlayerStatus { Title = Label(cur), Position = p.Position, Duration = p.Duration, Paused = p.Paused } : null,
            Cast = c is null ? null : new ApiCastStatus
            {
                Title = c.Title, Tv = c.Tv.Name, State = lib.Casting.Status?.State, Line = lib.Casting.StatusLine(),
                Position = lib.Casting.Status?.Position, Duration = lib.Casting.Status?.Duration,
            },
        });
    }

    public Task<ApiLibraryList> Library() => Task.FromResult(new ApiLibraryList { Titles = lib.Titles.Select(Summary).ToList() });

    public async Task<ApiTVList> Tvs() =>
        new() { Tvs = (await FindTvs()).Select(t => new ApiTV { Name = t.Name, Address = Address(t) }).ToList() };

    static string Address(TVDevice t) => Uri.TryCreate(t.Location, UriKind.Absolute, out var u) ? u.Host : t.Location;

    async Task<IReadOnlyList<TVDevice>> FindTvs()
    {
        var c = lib.Casting;
        if (c.Devices.Count == 0 || !c.Searching) c.Search(force: true);
        for (var i = 0; i < 50 && c.Searching; i++) await Task.Delay(100);
        return c.Devices;
    }

    public Task<ApiResult> Play(ApiPlayRequest body)
    {
        if (Find(body.Id, body.Title) is not { } t) return Task.FromResult(Fail(NotFound(body.Title)));
        if (Pick(t, body.Season, body.Episode) is not { } item) return Task.FromResult(Fail($"{t.DisplayTitle} has no S{body.Season ?? 1} · E{body.Episode}"));
        lib.Play(item, body.FromStart ?? false);
        return Task.FromResult(new ApiResult { Ok = true, Message = $"Playing {Label(item)}", Title = Summary(t) });
    }

    public Task<ApiResult> ContinueWatching()
    {
        if (lib.ContinueTitle is not { } t) return Task.FromResult(Fail("Nothing to continue"));
        lib.Play(t.Item);
        return Task.FromResult(new ApiResult { Ok = true, Message = $"Playing {Label(t.Item)}", Title = Summary(t) });
    }

    public Task<ApiResult> Pause()
    {
        if (lib.Casting.Current is not null) { lib.Casting.TogglePause(); return Task.FromResult(new ApiResult { Ok = true, Message = "Paused or resumed on the TV" }); }
        if (lib.Player.IsActive) { lib.Player.TogglePause(); return Task.FromResult(new ApiResult { Ok = true, Message = lib.Player.Paused ? "Playing" : "Paused" }); }
        return Task.FromResult(Fail("Nothing is playing"));
    }

    public Task<ApiResult> Next()
    {
        if (lib.Casting.Current is { } c)
        {
            if (lib.EpisodeAfter(c.Item) is not { } n) return Task.FromResult(Fail("That was the last episode"));
            lib.Casting.Cast(n, c.Tv);
            return Task.FromResult(new ApiResult { Ok = true, Message = $"Playing {Label(n)} on {c.Tv.Name}" });
        }
        if (lib.Player.Current is not { } cur) return Task.FromResult(Fail("Nothing is playing"));
        if (lib.EpisodeAfter(cur) is not { } next) return Task.FromResult(Fail("That was the last episode"));
        lib.Play(next);
        return Task.FromResult(new ApiResult { Ok = true, Message = $"Playing {Label(next)}" });
    }

    public Task<ApiResult> Stop()
    {
        var any = lib.Casting.Current is not null || lib.Player.IsActive;
        lib.Casting.Stop();
        lib.Player.Stop();
        return Task.FromResult(any ? new ApiResult { Ok = true, Message = "Stopped" } : Fail("Nothing is playing"));
    }

    public Task<ApiResult> Open(ApiTitleRequest body)
    {
        if (Find(body.Id, body.Title) is not { } t) return Task.FromResult(Fail(NotFound(body.Title)));
        lib.SendCommand("open", t.Id);
        return Task.FromResult(new ApiResult { Ok = true, Message = $"Showing {t.DisplayTitle}", Title = Summary(t) });
    }

    public Task<ApiResult> Search(ApiSearchRequest body)
    {
        lib.SendCommand("search", body.Query);
        return Task.FromResult(new ApiResult { Ok = true, Message = $"Searching for “{body.Query}”" });
    }

    public async Task<ApiResult> Cast(ApiCastRequest body)
    {
        if (Casting.Go2tv is null) return Fail("Play on TV needs go2tv (see the README)");
        if (Find(body.Id, body.Title) is not { } t) return Fail(NotFound(body.Title));
        if (Pick(t, body.Season, body.Episode) is not { } item) return Fail($"{t.DisplayTitle} has no S{body.Season ?? 1} · E{body.Episode}");
        var tvs = await FindTvs();
        if (tvs.Count == 0) return Fail("No TVs found. Add yours by address in Settings.");
        var want = body.Tv?.Trim();
        var tv = want is { Length: > 0 }
            ? tvs.FirstOrDefault(d => string.Equals(d.Name, want, StringComparison.OrdinalIgnoreCase) || Address(d) == want || d.Location == want)
              ?? tvs.FirstOrDefault(d => d.Name.Contains(want, StringComparison.OrdinalIgnoreCase))
            : tvs.Count == 1 ? tvs[0] : null;
        if (tv is null) return Fail($"Which TV? {string.Join(", ", tvs.Select(d => d.Name))}");
        lib.Casting.Cast(item, tv);
        return new ApiResult { Ok = true, Message = $"Playing {Label(item)} on {tv.Name}", Title = Summary(t) };
    }
}

/// minicine://play?title=…, open, search?q=…, continue, pause, next, stop: the same actions as the API, for launchers,
/// shortcuts and scripts. Each app registers the scheme (Windows: registry; Linux: the .desktop file) and passes the
/// link here; a second launch with a link forwards it to the running app.
public static class Links
{
    public static async Task<string> HandleAsync(Library lib, string uri)
    {
        if (!Uri.TryCreate(uri, UriKind.Absolute, out var u) || u.Scheme != "minicine") return "Not a minicine:// link";
        var q = System.Web.HttpUtility.ParseQueryString(u.Query);
        var arg = q["title"] ?? q["q"] ?? q["query"] ?? "";
        var api = new MinicineApi(lib);
        var r = u.Host switch
        {
            "play" => await api.Play(new ApiPlayRequest { Title = arg }),
            "open" => await api.Open(new ApiTitleRequest { Title = arg }),
            "search" => await api.Search(new ApiSearchRequest { Query = arg }),
            "continue" => await api.ContinueWatching(),
            "pause" => await api.Pause(),
            "next" => await api.Next(),
            "stop" => await api.Stop(),
            _ => new ApiResult { Ok = false, Message = $"Minicine doesn’t know minicine://{u.Host}" },
        };
        if (!r.Ok) lib.ShowToast(r.Message);
        return r.Message;
    }
}

/// The control channel the `minicine` command talks to: a Unix socket in Minicine's data folder (macOS, Linux; only your user
/// can open it) or a named pipe only your user can open (Windows). Nothing on the network can reach it. One line of
/// JSON per request, {"method","path","body"}, answered with {"status","body"} through the generated ApiRouter on the
/// UI thread. Off until turned on in Settings (Settings.ApiEnabled).
public sealed class ApiServer(Library lib)
{
    /// Where the running app listens: a socket path, or a pipe name on Windows.
    public static string Endpoint => Environment.GetEnvironmentVariable("MINICINE_CONTROL") is { Length: > 0 } e ? e
        : Paths.IsWindows ? $"minicine-control-{Environment.UserName}"
        : Path.Combine(Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR") is { Length: > 0 } r && !OperatingSystem.IsMacOS() ? r : Paths.Data, "minicine-control.sock");

    CancellationTokenSource? cts;
    Socket? socket;
    public bool Running => cts is not null;
    /// Why it couldn't start, for Settings to show.
    public string? Error { get; private set; }

    /// Starts or stops it to match Settings.ApiEnabled.
    public void Apply()
    {
        if (lib.Settings.ApiEnabled == Running) return;
        if (!lib.Settings.ApiEnabled)
        {
            cts?.Cancel(); cts = null;
            socket?.Dispose(); socket = null;
            if (!Paths.IsWindows) try { File.Delete(Endpoint); } catch { }
            lib.Touch();
            return;
        }
        try
        {
            cts = new CancellationTokenSource();
            if (OperatingSystem.IsWindows()) _ = PipeLoop(cts.Token);
            else
            {
                try { File.Delete(Endpoint); } catch { }
                var sk = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
                sk.Bind(new UnixDomainSocketEndPoint(Endpoint));
                File.SetUnixFileMode(Endpoint, UnixFileMode.UserRead | UnixFileMode.UserWrite);
                sk.Listen(8);
                socket = sk;
                _ = SocketLoop(sk, cts.Token);
            }
            Error = null;
        }
        catch (Exception e) { Error = $"Couldn’t start: {e.Message}"; cts = null; }
        lib.Touch();
    }

    async Task SocketLoop(Socket sk, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            Socket c;
            try { c = await sk.AcceptAsync(ct); } catch { return; }
            _ = Serve(new NetworkStream(c, ownsSocket: true));
        }
    }

    async Task PipeLoop(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var pipe = new System.IO.Pipes.NamedPipeServerStream(Endpoint, System.IO.Pipes.PipeDirection.InOut,
                System.IO.Pipes.NamedPipeServerStream.MaxAllowedServerInstances, System.IO.Pipes.PipeTransmissionMode.Byte,
                System.IO.Pipes.PipeOptions.Asynchronous | System.IO.Pipes.PipeOptions.CurrentUserOnly);
            try { await pipe.WaitForConnectionAsync(ct); } catch { await pipe.DisposeAsync(); return; }
            _ = Serve(pipe);
        }
    }

    async Task Serve(Stream s)
    {
        await using var _ = s;
        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            var reader = new StreamReader(s, new UTF8Encoding(false));
            var line = await reader.ReadLineAsync(timeout.Token);
            if (line is null || line.Length > 64 * 1024) return;
            string method, path, body;
            try
            {
                using var doc = System.Text.Json.JsonDocument.Parse(line);
                var r = doc.RootElement;
                method = r.GetProperty("method").GetString()!.ToUpperInvariant();
                path = r.GetProperty("path").GetString()!;
                body = r.TryGetProperty("body", out var b) ? b.GetRawText() : "";
            }
            catch { await Write(s, 400, Err("Send one line of JSON: {\"method\", \"path\", \"body\"}")); return; }
            // On the UI thread, like everything else that touches the library.
            var done = new TaskCompletionSource<(int, string)>();
            lib.Post(async () =>
            {
                try { done.SetResult(await ApiRouter.Dispatch(new MinicineApi(lib), method, path, body)); }
                catch (Exception e) { done.SetResult((500, Err(e.Message))); }
            });
            var (status, json) = await done.Task.WaitAsync(timeout.Token);
            await Write(s, status, json);
        }
        catch { }
    }

    static string Err(string m) => System.Text.Json.JsonSerializer.Serialize(new ApiResult { Ok = false, Message = m }, ApiRouter.Json);

    static async Task Write(Stream s, int status, string json)
    {
        await s.WriteAsync(Encoding.UTF8.GetBytes($"{{\"status\":{status},\"body\":{json}}}\n"));
        await s.FlushAsync();
    }
}

/// The `minicine` command (Windows: minicine.com beside Minicine.exe; Linux: the app binary itself; macOS: Remote.swift): turns
/// its arguments into a request with the generated ApiCli, sends it to the running app, prints the answer.
public static class MinicineCommand
{
    public static bool IsCommand(string[] args) => args.Length > 0 && ApiCli.IsCommand(args[0]);

    /// Runs `minicine <command>`; the process exit code (0 = it worked).
    public static int Run(string[] args)
    {
        var req = ApiCli.Parse(args, out var error, out var json);
        if (req is not { } r) { Console.Error.WriteLine(error); return error == ApiCli.Help ? 0 : 2; }
        string reply;
        try
        {
            using Stream s = Connect();
            var line = System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, object?>
            {
                ["method"] = r.Method, ["path"] = r.Path,
                ["body"] = r.Body.Length > 0 ? System.Text.Json.JsonDocument.Parse(r.Body).RootElement : null,
            });
            s.Write(Encoding.UTF8.GetBytes(line + "\n")); s.Flush();
            reply = new StreamReader(s, Encoding.UTF8).ReadLine() ?? "";
        }
        catch
        {
            Console.Error.WriteLine("Minicine isn’t running, or the minicine command is off (Minicine’s Settings → Control from other apps).");
            return 3;
        }
        using var doc = System.Text.Json.JsonDocument.Parse(reply);
        var status = doc.RootElement.GetProperty("status").GetInt32();
        var body = doc.RootElement.GetProperty("body");
        if (json) { Console.WriteLine(body.GetRawText()); return status == 200 && Ok(body) ? 0 : 1; }
        Console.WriteLine(Describe(r.Path, body));
        return status == 200 && Ok(body) ? 0 : 1;
    }

    static bool Ok(System.Text.Json.JsonElement b) => !b.TryGetProperty("ok", out var ok) || ok.GetBoolean();

    static Stream Connect()
    {
        if (Paths.IsWindows)
        {
            var p = new System.IO.Pipes.NamedPipeClientStream(".", ApiServer.Endpoint, System.IO.Pipes.PipeDirection.InOut, System.IO.Pipes.PipeOptions.CurrentUserOnly);
            p.Connect(2000);
            return p;
        }
        var sk = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        sk.Connect(new UnixDomainSocketEndPoint(ApiServer.Endpoint));
        return new NetworkStream(sk, ownsSocket: true);
    }

    /// The answer for a person: the message, or a short listing.
    public static string Describe(string path, System.Text.Json.JsonElement b)
    {
        static string S(System.Text.Json.JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind != System.Text.Json.JsonValueKind.Null ? (v.ValueKind == System.Text.Json.JsonValueKind.String ? v.GetString()! : v.GetRawText()) : "";
        static string T(double s) => TimeSpan.FromSeconds((int)s) is var t && t.TotalHours >= 1 ? $"{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $"{t.Minutes}:{t.Seconds:00}";
        switch (path)
        {
            case "/api/status":
                var lines = new List<string>();
                if (b.TryGetProperty("player", out var p))
                    lines.Add($"{(p.GetProperty("paused").GetBoolean() ? "Paused" : "Playing")}: {S(p, "title")} · {T(p.GetProperty("position").GetDouble())} of {T(p.GetProperty("duration").GetDouble())}");
                if (b.TryGetProperty("cast", out var c)) lines.Add($"On {S(c, "tv")}: {S(c, "title")} · {S(c, "line")}");
                return lines.Count > 0 ? string.Join("\n", lines) : "Nothing is playing";
            case "/api/library":
                return string.Join("\n", b.GetProperty("titles").EnumerateArray().Select(t =>
                    $"{S(t, "name")}{(S(t, "year") is { Length: > 0 } y ? $" ({y})" : "")}{(S(t, "next") is { Length: > 0 } n ? $" · next {n}" : "")}{(t.GetProperty("inProgress").GetBoolean() ? " · in progress" : "")}"));
            case "/api/tvs":
                var tvs = b.GetProperty("tvs").EnumerateArray().Select(t => $"{S(t, "name")} ({S(t, "address")})").ToList();
                return tvs.Count > 0 ? string.Join("\n", tvs) : "No TVs found";
            default:
                return S(b, "message");
        }
    }

    /// The `minicine` command shipped with this app, if any.
    public static string? Path => Paths.IsWindows
        ? System.IO.Path.Combine(AppContext.BaseDirectory, "minicine.com") is var com && File.Exists(com) ? com : null
        : Environment.ProcessPath is { } p && System.IO.Path.GetFileName(p) == "minicine" ? p : null;

    /// Whether typing `minicine` in a terminal finds it.
    public static bool Installed => (Environment.GetEnvironmentVariable("PATH") ?? "").Split(System.IO.Path.PathSeparator)
        .Concat(Paths.IsWindows ? (Environment.GetEnvironmentVariable("PATH", EnvironmentVariableTarget.User) ?? "").Split(';') : [])
        .Any(d => d.Length > 0 && (File.Exists(System.IO.Path.Combine(d, Paths.IsWindows ? "minicine.com" : "minicine"))));

    /// Puts `minicine` on the PATH: Windows adds the app's folder to the user's PATH; Linux links ~/.local/bin/minicine.
    public static string Install()
    {
        if (Path is not { } exe) return "The minicine command isn’t in this copy of Minicine.";
        try
        {
            if (Paths.IsWindows)
            {
                var dir = AppContext.BaseDirectory.TrimEnd('\\');
                var user = Environment.GetEnvironmentVariable("PATH", EnvironmentVariableTarget.User) ?? "";
                if (!user.Split(';').Contains(dir, StringComparer.OrdinalIgnoreCase))
                    Environment.SetEnvironmentVariable("PATH", user.Length > 0 ? $"{user};{dir}" : dir, EnvironmentVariableTarget.User);
                return "Added. Open a new terminal and type: minicine help";
            }
            var bin = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin");
            Directory.CreateDirectory(bin);
            var link = System.IO.Path.Combine(bin, "minicine");
            if (File.Exists(link) || new FileInfo(link).LinkTarget is not null) File.Delete(link);
            File.CreateSymbolicLink(link, exe);
            return (Environment.GetEnvironmentVariable("PATH") ?? "").Split(':').Contains(bin)
                ? "Installed. Type: minicine help" : $"Installed in {bin}. Add that folder to your PATH, then type: minicine help";
        }
        catch (Exception e) { return $"Couldn’t install it: {e.Message}"; }
    }
}
