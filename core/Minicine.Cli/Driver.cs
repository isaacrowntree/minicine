using System.Collections.Concurrent;
using System.Text.Json;
using System.Text.Json.Nodes;
using Minicine;

/// `minicine-cli --driver`: the integration-test driver for Windows and Linux. Reads one JSON command per line on stdin and
/// answers each with one JSON line on stdout; the same protocol as `Minicine --driver` on macOS (macos/Sources/Minicine/Driver.swift),
/// so tests/integration/ is written once for all three. See tests/integration/PROTOCOL.md.
static class Driver
{
    /// The library posts its updates to the thread it was made on, like the apps' UI threads: this is that thread.
    sealed class Loop : SynchronizationContext
    {
        readonly BlockingCollection<(SendOrPostCallback, object?)> queue = [];
        public override void Post(SendOrPostCallback d, object? state) => queue.Add((d, state));
        public void Run() { foreach (var (d, s) in queue.GetConsumingEnumerable()) d(s); }
    }

    public static int Run()
    {
        if (Environment.GetEnvironmentVariable("MINICINE_DATA") is not { Length: > 0 })
        {
            Console.Error.WriteLine("--driver needs MINICINE_DATA (a scratch folder), so it never touches your real library or player");
            return 2;
        }
        var loop = new Loop();
        SynchronizationContext.SetSynchronizationContext(loop);
        var lib = new Library();
        var toasts = new List<string>();
        string? lastToast = null;
        lib.Changed += () => { if (lib.Toast is { } t && t != lastToast) toasts.Add(t); lastToast = lib.Toast; };
        _ = lib.StartAsync();
        var stdout = Console.Out;
        var reader = new Thread(() =>
        {
            while (Console.ReadLine() is { } line)
            {
                JsonObject req;
                try { req = JsonNode.Parse(line)!.AsObject(); } catch { continue; }
                var done = new TaskCompletionSource<JsonObject>();
                loop.Post(async _ =>
                {
                    try { done.SetResult(await Handle(req, lib, toasts)); }
                    catch (Exception e) { done.SetResult(new JsonObject { ["ok"] = false, ["error"] = e.Message }); }
                }, null);
                var reply = done.Task.Result;
                if (req["id"] is { } id) reply["id"] = id.DeepClone();
                stdout.WriteLine(reply.ToJsonString());
                stdout.Flush();
                if ((string?)req["cmd"] == "quit") break;
            }
            loop.Post(_ => { lib.Casting.StopForQuit(); Environment.Exit(0); }, null);
        }) { IsBackground = true };
        reader.Start();
        loop.Run();
        return 0;
    }

    static async Task Wait(double seconds, Func<bool> done)
    {
        var end = DateTime.UtcNow.AddSeconds(seconds);
        while (!done() && DateTime.UtcNow < end) await Task.Delay(100);
    }

    static JsonNode? N(object? v) => v is null ? null : JsonValue.Create(v);

    static async Task<JsonObject> Handle(JsonObject r, Library lib, List<string> toasts)
    {
        var c = lib.Casting; var p = lib.Player;
        Item? Item() => (string?)r["path"] is { } path ? lib.ItemAtPath(path) : null;
        JsonObject ItemJson(Item i)
        {
            var (a, s) = lib.TrackChoiceFor(i).Resolved(i);
            return new() { ["path"] = i.Path, ["title"] = i.Title, ["kind"] = i.Kind.ToString().ToLowerInvariant(), ["resume"] = i.Resume,
                           ["watched"] = lib.IsWatched(i.Id), ["played"] = i.LastPlayed is not null, ["audio"] = N(a?.N), ["sub"] = N(s?.N) };
        }
        switch ((string?)r["cmd"])
        {
            case "hello":
                return new() { ["ok"] = true, ["platform"] = Paths.IsWindows ? "windows" : OperatingSystem.IsMacOS() ? "macos-core" : "linux",
                               ["player"] = p.PlayerPath is { } pp && Path.GetFileNameWithoutExtension(pp).StartsWith("mpvnet") ? "mpvnet" : "mpv", ["go2tv"] = Casting.Go2tv };
            case "library":
                await Wait(120, () => lib.Loaded);
                return new() { ["ok"] = lib.Loaded, ["items"] = new JsonArray(lib.Items.OrderBy(i => i.Path, StringComparer.Ordinal).Select(i => (JsonNode)ItemJson(i)).ToArray()) };
            case "item":
                return Item() is { } it ? new() { ["ok"] = true, ["item"] = ItemJson(it) } : new() { ["ok"] = false, ["error"] = "no such item" };
            case "set-resume":
            {
                var path = (string)r["path"]!; var t = (double)r["seconds"]!;
                Directory.CreateDirectory(Paths.WatchLater);
                File.WriteAllText(Path.Combine(Paths.WatchLater, Util.Md5(path).ToUpperInvariant()), $"start={t.ToString(System.Globalization.CultureInfo.InvariantCulture)}\n");
                lib.RefreshResume();
                return new() { ["ok"] = lib.ItemAtPath(path)?.Resume == t };
            }
            case "play":
                if (Item() is not { } pi) return new() { ["ok"] = false, ["error"] = "no such item" };
                await p.PlayAsync(pi, (bool?)r["fromStart"] ?? false);
                return new() { ["ok"] = true };
            case "player":
                return new() { ["ok"] = true, ["active"] = p.IsActive, ["path"] = p.Current?.Path, ["position"] = p.Position, ["duration"] = p.Duration,
                               ["paused"] = p.Paused, ["aid"] = N(p.Aid), ["sid"] = N(p.Sid) };
            case "player-pause": p.TogglePause(); return new() { ["ok"] = true };
            case "player-seek": p.SeekTo((double?)r["to"] ?? 0); return new() { ["ok"] = true };
            case "player-stop": p.Stop(); return new() { ["ok"] = true };
            case "tvs":
                if (r["addresses"] is JsonArray a) c.SetAddresses(a.Select(x => (string)x!)); else c.Search(force: true);
                await Task.Delay(200);
                await Wait(15, () => !c.Searching);
                return new() { ["ok"] = true, ["tvs"] = new JsonArray(c.Devices.Select(d => (JsonNode)new JsonObject { ["name"] = d.Name, ["location"] = d.Location, ["control"] = d.Control }).ToArray()) };
            case "cast":
                if (Item() is not { } ci || c.Devices.FirstOrDefault(d => d.Location == (string?)r["tv"]) is not { } tv) return new() { ["ok"] = false, ["error"] = "no such item or TV" };
                c.Cast(ci, tv);
                return new() { ["ok"] = true };
            case "cast-status":
            {
                var s = c.Current;
                return new() { ["ok"] = true, ["active"] = s is not null, ["phase"] = s?.Phase.ToString().ToLowerInvariant(), ["state"] = c.Status?.State,
                               ["transportStatus"] = c.Status?.TransportStatus, ["position"] = c.Status?.Position ?? 0, ["duration"] = c.Status?.Duration ?? 0,
                               ["note"] = s?.Note, ["transcoding"] = s?.Transcoding ?? false, ["line"] = c.StatusLine() };
            }
            case "cast-pause": c.TogglePause(); return new() { ["ok"] = true };
            case "cast-skip": c.Skip((bool?)r["forward"] ?? true); return new() { ["ok"] = true };
            case "cast-stop": c.Stop(); return new() { ["ok"] = true };
            case "toasts": return new() { ["ok"] = true, ["toasts"] = new JsonArray(toasts.Select(t => (JsonNode)JsonValue.Create(t)!).ToArray()) };
            case "api":
                lib.SetApiEnabled((bool?)r["on"] ?? true);
                return new() { ["ok"] = true, ["running"] = lib.Api.Running, ["endpoint"] = ApiServer.Endpoint, ["error"] = lib.Api.Error };
            case "quit": return new() { ["ok"] = true };
            default: return new() { ["ok"] = false, ["error"] = "unknown command" };
        }
    }
}
