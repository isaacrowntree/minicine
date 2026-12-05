using System.Diagnostics;
using System.IO.Pipes;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Minicine;

/// Line-delimited JSON over mpv's IPC server: a named pipe on Windows, a Unix socket elsewhere.
sealed class MpvIpc : IDisposable
{
    readonly Stream stream;
    readonly StreamWriter writer;
    readonly object writeLock = new();
    int nextId;
    readonly Dictionary<int, Action<JsonElement>> replies = [];
    public event Action<JsonElement>? Event;
    public event Action? Closed;

    MpvIpc(Stream s) { stream = s; writer = new StreamWriter(s, new UTF8Encoding(false)) { AutoFlush = true, NewLine = "\n" }; _ = ReadLoop(); }

    public static MpvIpc? Connect(string endpoint)
    {
        try
        {
            if (Paths.IsWindows)
            {
                var pipe = new NamedPipeClientStream(".", endpoint.Replace(@"\\.\pipe\", ""), PipeDirection.InOut, PipeOptions.Asynchronous);
                pipe.Connect(300);
                return new MpvIpc(pipe);
            }
            if (!File.Exists(endpoint)) return null;
            var sock = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            sock.Connect(new UnixDomainSocketEndPoint(endpoint));
            return new MpvIpc(new NetworkStream(sock, true));
        }
        catch { return null; }
    }

    public void Send(object[] command, Action<JsonElement>? reply = null)
    {
        int id;
        lock (writeLock) { id = ++nextId; if (reply is not null) lock (replies) replies[id] = reply; }
        var line = JsonSerializer.Serialize(new { command, request_id = id });
        try { lock (writeLock) writer.WriteLine(line); } catch { Dispose(); }
    }

    async Task ReadLoop()
    {
        using var reader = new StreamReader(stream, Encoding.UTF8);
        try
        {
            while (await reader.ReadLineAsync() is { } line)
            {
                JsonElement j;
                try { j = JsonDocument.Parse(line).RootElement.Clone(); } catch { continue; }
                if (j.TryGetProperty("request_id", out var rid) && rid.ValueKind == JsonValueKind.Number && rid.GetInt32() is var id and not 0)
                {
                    Action<JsonElement>? r;
                    lock (replies) { replies.Remove(id, out r); }
                    r?.Invoke(j);
                }
                else if (j.TryGetProperty("event", out _)) Event?.Invoke(j);
            }
        }
        catch { }
        Dispose();
    }

    bool disposed;
    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        try { stream.Dispose(); } catch { }
        Closed?.Invoke();
    }
}

/// Drives mpv as an external player: one reused window, live position, watched marking, auto-play of the next episode,
/// and the audio/subtitle tracks Minicine chose. Mirrors macos/Sources/Minicine/Player.swift (which drives IINA, built on mpv).
public sealed class Player
{
    readonly Library lib;
    MpvIpc? ipc;
    Timer? poll;
    string? finishedId;
    bool seekToStart, launching;
    DateTime ignoreTrackEventsUntil = DateTime.MinValue;
    public int? Aid { get; private set; }
    public int? Sid { get; private set; }
    int? pid;

    public Item? Current { get; private set; }
    public double Position { get; private set; }
    public double Duration { get; private set; }
    public bool Paused { get; private set; }
    public bool IsActive => Current is not null;

    internal Player(Library lib) { this.lib = lib; }

    /// mpv.net (a Windows front end for mpv) if installed, else mpv. Settings can point at any mpv-compatible player.
    public string? PlayerPath => lib.Settings.PlayerPath is { Length: > 0 } p && File.Exists(p) ? p
        : (Paths.IsWindows ? Tools.Find("mpvnet") : null) ?? Tools.Find("mpv");

    public async Task PlayAsync(Item item, bool fromStart)
    {
        if (ipc is { } c)
        {
            c.Send(["write-watch-later-config"]);       // keep the outgoing file's resume point
            seekToStart = fromStart;
            c.Send(["loadfile", item.Path, "replace"]);
            BringForward();
            return;
        }
        if (launching) return;
        var exe = PlayerPath;
        if (exe is null) { lib.ShowToast("Install mpv to play videos (see the README)"); return; }
        launching = true;
        try
        {
            if (!Paths.IsWindows) try { File.Delete(Paths.IpcServer); } catch { }
            seekToStart = fromStart;
            // Its terminal output is discarded: inherited, it would interleave with whatever Minicine writes (the test driver's replies).
            var psi = new ProcessStartInfo(exe) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true };
            // MINICINE_PLAYER_ARGS (integration tests): replaces full screen with these flags, e.g. --vo=null --ao=null.
            var look = Environment.GetEnvironmentVariable("MINICINE_PLAYER_ARGS") is { Length: > 0 } t ? t.Split(' ', StringSplitOptions.RemoveEmptyEntries) : ["--fs", "--force-window=immediate"];
            foreach (var a in look.Concat(new[] { "--keep-open=yes", $"--input-ipc-server={Paths.IpcServer}",
                                      "--save-position-on-quit=yes", $"--watch-later-directory={Paths.WatchLater}", item.Path }))
                psi.ArgumentList.Add(a);
            if (Process.Start(psi) is { } proc)
            {
                proc.OutputDataReceived += (_, _) => { }; proc.ErrorDataReceived += (_, _) => { };
                proc.BeginOutputReadLine(); proc.BeginErrorReadLine();
            }
            for (var i = 0; i < 60 && ipc is null; i++) { await Task.Delay(250); Attach(launched: true); }
        }
        finally { launching = false; }
    }

    /// After Minicine restarts, pick up a player it launched earlier (if it's still open).
    public void Reattach() { if (ipc is null) Attach(launched: false); }

    bool Attach(bool launched)
    {
        var c = MpvIpc.Connect(Paths.IpcServer);
        if (c is null) return false;
        ipc = c;
        c.Event += e => lib.Post(() => Handle(e));
        c.Closed += () => lib.Post(Detached);
        var props = new[] { "path", "pause", "duration", "eof-reached", "aid", "sid" };
        for (var i = 0; i < props.Length; i++) c.Send(["observe_property", i + 1, props[i]]);
        c.Send(["get_property", "pid"], r => { if (r.TryGetProperty("data", out var d) && d.ValueKind == JsonValueKind.Number) pid = d.GetInt32(); });
        poll = new Timer(_ => lib.Post(Poll), null, 1000, 1000);
        // A player we just launched has usually loaded its first file before the socket accepted us, so that
        // file's "file-loaded" event (which applies the chosen tracks and "from the start") never reaches us.
        if (launched)
            c.Send(["get_property", "path"], r => lib.Post(() =>
            {
                if (!r.TryGetProperty("data", out var p) || p.ValueKind != JsonValueKind.String || lib.ItemAtPath(p.GetString()!) is not { } item) return;
                Current ??= item;
                ignoreTrackEventsUntil = DateTime.UtcNow.AddSeconds(4);
                if (seekToStart) { c.Send(["seek", 0, "absolute"]); seekToStart = false; }
                ApplyTracks(lib.TrackChoiceFor(item), item);
            }));
        return true;
    }

    void Poll()
    {
        ipc?.Send(["get_property", "time-pos"], r => lib.Post(() =>
        {
            if (Current is not { } cur || !r.TryGetProperty("data", out var d) || d.ValueKind != JsonValueKind.Number) return;
            Position = d.GetDouble();
            lib.SetLiveResume(cur.Id, Position);
            if (Duration > 0 && Position / Duration >= 0.92 && !lib.IsWatched(cur.Id)) lib.SetWatched([cur], true);
            lib.Touch();
        }));
    }

    void Handle(JsonElement e)
    {
        var ev = e.GetProperty("event").GetString();
        if (ev == "property-change")
        {
            var name = e.GetProperty("name").GetString();
            e.TryGetProperty("data", out var d);
            switch (name)
            {
                case "path":
                    if (d.ValueKind != JsonValueKind.String) return;
                    Current = lib.ItemAtPath(d.GetString()!);
                    ignoreTrackEventsUntil = DateTime.UtcNow.AddSeconds(4);
                    finishedId = null; Position = 0;
                    if (Current is not null) lib.MarkPlayed(Current);
                    break;
                case "pause": Paused = d.ValueKind == JsonValueKind.True; break;
                case "duration": Duration = d.ValueKind == JsonValueKind.Number ? d.GetDouble() : 0; break;
                case "eof-reached": if (d.ValueKind == JsonValueKind.True) Finished(); break;
                case "aid" or "sid":
                    int? v = d.ValueKind == JsonValueKind.Number ? d.GetInt32() : null;   // false / "no" = off
                    if (name == "aid") Aid = v; else Sid = v;
                    // A change made in the player after the file has settled becomes the rule for this track pattern.
                    if (DateTime.UtcNow > ignoreTrackEventsUntil && Current is { } cur) lib.LearnTracks(cur, Aid, Sid);
                    break;
            }
            lib.Touch();
        }
        else if (ev == "file-loaded")
        {
            if (seekToStart) { ipc?.Send(["seek", 0, "absolute"]); seekToStart = false; }
            ignoreTrackEventsUntil = DateTime.UtcNow.AddSeconds(4);
            ipc?.Send(["get_property", "path"], r => lib.Post(() =>
            {
                if (r.TryGetProperty("data", out var p) && p.ValueKind == JsonValueKind.String && lib.ItemAtPath(p.GetString()!) is { } item)
                {
                    Current = item;
                    ApplyTracks(lib.TrackChoiceFor(item), item);
                }
            }));
        }
        else if (ev == "end-file" && e.TryGetProperty("reason", out var reason) && reason.GetString() == "eof") Finished();
    }

    /// Sets the chosen audio/subtitle tracks on whatever is playing.
    /// Sets both tracks explicitly, exactly as the title's page shows them, so neither the player's own automatic
    /// choice nor the previous video's tracks decide.
    public void ApplyTracks(TrackChoice c, Item item)
    {
        ignoreTrackEventsUntil = DateTime.UtcNow.AddSeconds(3);
        var (a, s) = c.Resolved(item);
        ipc?.Send(["set_property", "aid", a is null ? "auto" : a.N]);
        ipc?.Send(["set_property", "sid", s is null ? "no" : s.N]);
    }

    void Finished()
    {
        if (Current is not { } cur || finishedId == cur.Id) return;
        finishedId = cur.Id;
        lib.SetWatched([cur], true);
        if (lib.Settings.AutoplayNext && cur.Kind == Kind.Episode && lib.EpisodeAfter(cur) is { } next)
        {
            lib.ShowToast($"Up next: {next.Title} {next.EpLabel}");
            lib.MarkPlayed(next);
            _ = PlayAsync(next, false);
        }
    }

    public void TogglePause() => ipc?.Send(["cycle", "pause"]);
    public void Seek(double by) => ipc?.Send(["seek", by, "relative"]);
    public void SeekTo(double t) { ipc?.Send(["seek", t, "absolute"]); Position = t; }
    public void Stop() => ipc?.Send(["quit-watch-later"]);
    public void PlayNext() { if (Current is { } c && lib.EpisodeAfter(c) is { } n) lib.Play(n); }

    public void BringForward()
    {
        // mpv raises its own window when a file loads; on Windows also ask the OS.
        if (Paths.IsWindows && pid is { } p) try { Native.Focus(Process.GetProcessById(p).MainWindowHandle); } catch { }
    }

    void Detached()
    {
        poll?.Dispose(); poll = null;
        ipc = null;
        var was = Current is not null;
        Current = null; pid = null;
        if (!Paths.IsWindows) try { File.Delete(Paths.IpcServer); } catch { }
        lib.Touch();
        if (!was) return;
        _ = Task.Delay(700).ContinueWith(_ => lib.Post(() => { lib.RefreshResume(); lib.NotifyPlayerClosed(); }));
    }
}

static class Native
{
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    public static void Focus(IntPtr h) { if (h != IntPtr.Zero) SetForegroundWindow(h); }
}
