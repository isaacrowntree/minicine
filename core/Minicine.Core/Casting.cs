using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace Minicine;

/// A TV (UPnP/DLNA media renderer) found on the network or added by address.
public sealed record TVDevice(string Name, string Location, string? Control, string? Udn)
{
    public string Id => Location;
}

/// What the TV says it's doing (UPnP AVTransport).
public sealed record TVStatus(string State, string TransportStatus, double Position, double Duration);

/// "Play on TV" through go2tv (https://github.com/alexballas/go2tv). Minicine finds the TVs, picks the tracks and hands the
/// file to go2tv, which serves it to the TV over DLNA; Minicine asks the TV itself what it's doing and drives pause/seek/stop
/// over UPnP. Mirrors macos/Sources/Minicine/Casting.swift (which talks to go2tv's keys instead; the behaviour is the same).
public sealed class Casting
{
    public enum Phase { Preparing, Waiting, Started }

    public sealed class Session
    {
        public required Guid Id { get; init; }
        public required Item Item { get; init; }
        public required TVDevice Tv { get; init; }
        public required string Title { get; init; }
        public string? Note { get; set; }
        public Phase Phase { get; set; } = Phase.Preparing;
        public string Preparing { get; set; } = "Getting ready…";
        public bool Transcoding { get; set; }   // -a: go2tv re-streams through ffmpeg (no seeking, so no resume or skip)
    }

    readonly Library lib;
    Process? process;
    CancellationTokenSource? watcher;
    DateTime lastSearch = DateTime.MinValue;

    public IReadOnlyList<TVDevice> Devices { get; private set; } = [];
    public bool Searching { get; private set; }
    public Session? Current { get; private set; }
    public TVStatus? Status { get; private set; }
    public DateTime? AskedAt { get; private set; }
    public bool Started => Current?.Phase == Phase.Started;
    public static string Log => Path.Combine(Paths.Data, "cast", "go2tv.log");

    internal Casting(Library lib) { this.lib = lib; }

    public IReadOnlyList<string> Addresses => lib.Settings.TvAddresses;
    public void SetAddresses(IEnumerable<string> list)
    {
        lib.Settings.TvAddresses = list.Select(a => a.Trim()).Where(a => a.Length > 0).Distinct().ToList();
        lib.SaveSettings();
        Search(force: true);
        lib.Touch();
    }
    public void AddAddress(string a) => SetAddresses([.. Addresses, a]);
    public void RemoveAddress(string a) => SetAddresses(Addresses.Where(x => x != a));

    /// go2tv: on PATH, or where its installers put it.
    public static string? Go2tv
    {
        get
        {
            if (Tools.Find("go2tv") is { } p) return p;
            string[] extra = Paths.IsWindows
                ? [Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "go2tv", "go2tv.exe"),
                   Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "go2tv", "go2tv.exe")]
                : OperatingSystem.IsMacOS() ? ["/Applications/go2tv.app/Contents/MacOS/go2tv"]
                : [Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "go2tv"), "/opt/go2tv/go2tv"];
            return extra.FirstOrDefault(File.Exists);
        }
    }

    // ---------- finding TVs ----------

    /// Asks the network for media renderers (multicast), and each added address directly (works with VPNs like WARP).
    public void Search(bool force = false)
    {
        if (Searching || (!force && DateTime.UtcNow - lastSearch < TimeSpan.FromSeconds(20))) return;
        Searching = true; lastSearch = DateTime.UtcNow; lib.Touch();
        var manual = Addresses.ToList();
        _ = Task.Run(async () =>
        {
            var locations = new HashSet<string>(await Ssdp.SearchAsync(manual.Where(m => !m.StartsWith("http")).ToList()));
            foreach (var m in manual.Where(m => m.StartsWith("http"))) locations.Add(m);
            var found = await Task.WhenAll(locations.Select(Ssdp.DescribeAsync));
            var list = found.OfType<TVDevice>().GroupBy(d => d.Udn ?? d.Location).Select(g => g.First()).OrderBy(d => d.Name).ToList();
            lib.Post(() => { Devices = list; Searching = false; lib.Touch(); });
        });
    }

    // ---------- playing ----------

    public void Cast(Item item, TVDevice tv)
    {
        if (Go2tv is not { } exe) { lib.ShowToast("Play on TV needs go2tv (see the README)"); return; }
        if (!File.Exists(item.Path)) { lib.ShowToast("That file is no longer there"); return; }
        var previous = process;
        Stop();
        var id = Guid.NewGuid();
        Current = new Session { Id = id, Item = item, Tv = tv, Title = item.Kind == Kind.Episode ? $"{item.Title} {item.EpLabel}" : item.Title };
        KeepAwake(true);
        lib.Touch();
        var (audio, sub) = lib.TrackChoiceFor(item).Resolved(item);
        var defaultAudio = item.AudioTracks.FirstOrDefault(t => t.IsDefault) ?? item.AudioTracks.FirstOrDefault();
        _ = Task.Run(async () =>
        {
            // go2tv serves on a fixed port: the last one must be gone before the next starts.
            if (previous is not null) try { await previous.WaitForExitAsync(new CancellationTokenSource(4000).Token); } catch { }
            // Subtitles go to the TV as a file (plain text). TVs play a file's default audio track, so when another one
            // is chosen (Japanese, say) Minicine casts a clone of the file with that track made the default: no extra disk
            // space (a reflink clone on btrfs/XFS), picture untouched, seeking, resume and subtitles all work. If no
            // clone can be made (Windows, ext4, not MKV), go2tv re-streams that audio through ffmpeg when no subtitles
            // are needed (no seeking then); otherwise the default audio plays and the bar says which track to pick.
            if (sub is not null) lib.Post(() => { if (Current?.Id == id) { Current.Preparing = "Getting subtitles ready…"; lib.Touch(); } });
            var subFile = sub is null ? null : await ExtractSubtitles(item, sub);
            var video = item.Path;
            string? note = null; var transcoding = false;
            if (audio is not null && audio.N != defaultAudio?.N)
            {
                lib.Post(() => { if (Current?.Id == id) { Current.Preparing = $"Getting {audio.Language} audio ready…"; lib.Touch(); } });
                if (await WithAudioDefault(item, audio) is { } clone) video = clone;
                else if (subFile is null && Tools.Find("ffmpeg") is not null) transcoding = true;
                else note = $"Choose {audio.Language} audio with your TV remote (audio track {audio.N}).";
            }
            var args = new List<string> { "-v", video, "-t", tv.Location };
            if (subFile is not null) args.AddRange(["-s", subFile]);
            if (transcoding && audio is not null && Tools.Find("ffmpeg") is { } ff) args.AddRange(["-a", audio.N.ToString(), "-ffmpeg", ff]);
            if (sub is not null && subFile is null) note = "These subtitles are pictures; turn them on with your TV remote.";
            lib.Post(() =>
            {
                if (Current?.Id != id) return;   // stopped, or another cast began, while preparing
                var p = Launch(exe, args);
                if (p is null) { Finish(); lib.ShowToast("Couldn’t start go2tv"); return; }
                process = p;
                var launched = DateTime.UtcNow;
                p.EnableRaisingEvents = true;
                p.Exited += (_, _) => lib.Post(() =>
                {
                    if (Current?.Id != id || process != p) return;
                    var quick = DateTime.UtcNow - launched < TimeSpan.FromSeconds(10) && !Started;
                    Finish();
                    // go2tv ending before the TV played means it couldn't reach the TV or the TV refused.
                    if (quick) lib.ShowToast($"{tv.Name} didn’t start playing. {LastError(Log)}".Trim());
                });
                Current.Note = note; Current.Transcoding = transcoding; Current.Phase = Phase.Waiting;
                AskedAt = DateTime.UtcNow;
                lib.MarkPlayed(item);
                Watch(id);
                lib.Touch();
            });
        });
    }

    /// go2tv draws an interactive screen and needs a terminal. Windows: a console without a window. Linux/macOS:
    /// `script` gives it a pseudo-terminal. Its screen output goes to cast/go2tv.log for diagnosing a cast that fails.
    static Process? Launch(string exe, List<string> args)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Log)!);
        ProcessStartInfo psi;
        if (Paths.IsWindows)
        {
            psi = new ProcessStartInfo(exe) { UseShellExecute = false, CreateNoWindow = true };
            foreach (var a in args) psi.ArgumentList.Add(a);
        }
        else
        {
            if (Tools.Find("script") is not { } script) return null;
            psi = new ProcessStartInfo(script) { UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
            var cmd = new[] { exe }.Concat(args).ToList();
            if (OperatingSystem.IsMacOS()) foreach (var a in new[] { "-q", "/dev/null" }.Concat(cmd)) psi.ArgumentList.Add(a);
            else foreach (var a in new[] { "-qfec", string.Join(' ', cmd.Select(ShellQuote)), "/dev/null" }) psi.ArgumentList.Add(a);
            psi.Environment["TERM"] = "xterm-256color";   // an app started from a desktop launcher may have none
            psi.Environment["COLUMNS"] = "120"; psi.Environment["LINES"] = "40";
        }
        // The computer must not sleep mid-film: it is the server the TV is reading from (Linux: hold an inhibitor).
        if (!Paths.IsWindows && !OperatingSystem.IsMacOS() && Tools.Find("systemd-inhibit") is { } inhibit)
        {
            var inner = new[] { psi.FileName }.Concat(psi.ArgumentList).ToList();
            psi.FileName = inhibit; psi.ArgumentList.Clear();
            foreach (var a in new[] { "--what=sleep:idle", "--who=Minicine", "--why=Playing a video on a TV", "--mode=block" }.Concat(inner)) psi.ArgumentList.Add(a);
        }
        try
        {
            var p = Process.Start(psi);
            if (p is null) return null;
            if (psi.RedirectStandardOutput)
            {
                // Shared, and never a reason to fail: the last cast's copy may still hold the log open for a moment
                // (.NET emulates Windows file locks on Unix), and the log is only for diagnosing a cast that fails.
                Stream log;
                try { log = new FileStream(Log, FileMode.Create, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete); }
                catch { log = Stream.Null; }
                _ = Task.Run(async () => { try { await p.StandardOutput.BaseStream.CopyToAsync(log); } catch { } finally { log.Dispose(); } });
                _ = p.StandardError.ReadToEndAsync();
            }
            else File.WriteAllText(Log, "");
            return p;
        }
        catch { return null; }
    }

    static string ShellQuote(string s) => "'" + s.Replace("'", "'\\''") + "'";

    /// Stops what's playing on the TV and closes go2tv.
    public void Stop()
    {
        var p = process; var control = Current?.Tv.Control;
        Finish();
        if (p is null) return;
        _ = Task.Run(async () =>
        {
            if (control is not null) await Ssdp.SoapAsync(control, "Stop");
            try { if (!p.HasExited) p.Kill(entireProcessTree: true); } catch { }
        });
    }

    /// Quitting Minicine: stop the TV before go2tv (its child) is cut off mid-stream.
    public void StopForQuit()
    {
        var p = process; var control = Current?.Tv.Control;
        Finish();
        if (control is not null) Ssdp.SoapAsync(control, "Stop").Wait(2000);
        try { if (p is { HasExited: false }) p.Kill(entireProcessTree: true); } catch { }
    }

    void Finish()
    {
        RemoveClones();
        process = null;
        watcher?.Cancel(); watcher = null;
        Current = null; Status = null; AskedAt = null;
        KeepAwake(false);
        lib.Touch();
    }

    public void TogglePause()
    {
        if (Current?.Tv.Control is not { } c) return;
        var playing = Status?.State == "PLAYING";
        _ = Ssdp.SoapAsync(c, playing ? "Pause" : "Play", playing ? "" : "<Speed>1</Speed>");
    }

    /// 10 s back / 30 s forward. Not while go2tv re-streams through ffmpeg (that stream can't seek).
    public bool CanSkip => Started && Current is { Transcoding: false };
    public void Skip(bool forward)
    {
        if (!CanSkip || Current?.Tv.Control is not { } c || Status is not { } s) return;
        var to = Math.Max(0, s.Position + (forward ? 30 : -10));
        if (s.Duration > 0) to = Math.Min(to, s.Duration - 2);
        _ = Ssdp.SeekAsync(c, to);
    }

    /// Asks the TV every 2 s what it's doing. Once it plays: resumes at your saved place (direct play only) and keeps that
    /// place up to date (`CastPlace`), marks the item watched past 92%, and ends the cast when the TV stops (end of the video, or Stop on its remote).
    void Watch(Guid id)
    {
        if (Current is not { } s || s.Tv.Control is not { } control) return;
        var cts = watcher = new CancellationTokenSource();
        _ = Task.Run(async () =>
        {
            int stoppedPolls = 0, failedPolls = 0;
            var markedWatched = false;
            CastPlace? place = null;
            double lastPosition = 0, lastDuration = 0;
            while (!cts.IsCancellationRequested)
            {
                try { await Task.Delay(2000, cts.Token); } catch { return; }
                var st = await Ssdp.StatusAsync(control);
                var done = new TaskCompletionSource<bool>();
                lib.Post(() =>
                {
                    if (cts.IsCancellationRequested || Current?.Id != id) { done.SetResult(true); return; }
                    if (st is null)
                    {
                        // The TV stopped answering (turned off, left the network) for a good while: end the cast.
                        if (++failedPolls >= 15 && Started) { Stop(); lib.ShowToast($"Lost touch with {s.Tv.Name}"); done.SetResult(true); return; }
                        done.SetResult(false); return;
                    }
                    failedPolls = 0;
                    Status = st;
                    if (st.State == "PLAYING" && s.Phase != Phase.Started)
                    {
                        s.Phase = Phase.Started;
                        place = new CastPlace(s.Item.Resume, st.Duration, canSeek: !s.Transcoding);
                    }
                    if (st.State == "PLAYING" && st.Duration > 0) { lastPosition = st.Position; lastDuration = st.Duration; }
                    if (!markedWatched && st.Duration > 0 && st.Position / st.Duration >= 0.92) { markedWatched = true; lib.SetWatched([s.Item], true); lib.SavePlace(s.Item, 0); }
                    if (!markedWatched && place is { } pl)
                    {
                        var (what, t) = pl.Next(st.State, st.Position);
                        if (what == CastPlace.Do.Save) lib.SavePlace(s.Item, t);
                        else if (what == CastPlace.Do.GaveUp) lib.ShowToast($"{s.Tv.Name} wouldn’t skip to {Clock(t)}. Use its remote.");
                        else if (what == CastPlace.Do.Seek) _ = Task.Run(async () => { if (!await Ssdp.SeekAsync(control, t)) lib.Post(pl.Refused); });
                    }
                    if (st.TransportStatus == "ERROR_OCCURRED" && !Started) { Stop(); lib.ShowToast($"{s.Tv.Name} couldn’t play this file"); done.SetResult(true); return; }
                    if (Started && st.State is "STOPPED" or "NO_MEDIA_PRESENT")
                    {
                        if (++stoppedPolls >= 2)
                        {
                            // Polls are 2 s apart, so the end can fall between them: stopping in the last moments counts.
                            if (!markedWatched && lastDuration > 0 && (lastPosition >= lastDuration * 0.92 || lastDuration - lastPosition <= 5))
                            {
                                lib.SetWatched([s.Item], true);
                                lib.SavePlace(s.Item, 0);
                            }
                            Stop(); done.SetResult(true); return;
                        }
                    }
                    else stoppedPolls = 0;
                    lib.Touch();
                    done.SetResult(false);
                });
                if (await done.Task) return;
            }
        });
    }

    static string Clock(double s) { var t = TimeSpan.FromSeconds((int)s); return t.TotalHours >= 1 ? $"{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $"{t.Minutes}:{t.Seconds:00}"; }

    /// What the TV bar says the TV is doing.
    public string StatusLine(DateTime? now = null)
    {
        if (Current is not { } c) return "";
        switch (c.Phase)
        {
            case Phase.Preparing: return c.Preparing;
            case Phase.Waiting:
                if (Status?.State == "TRANSITIONING") return "The TV is loading the video…";
                var waited = AskedAt is { } a ? ((now ?? DateTime.UtcNow) - a).TotalSeconds : 0;
                return waited < 25 ? "Waiting for the TV… If it asks whether to allow this computer, choose Allow."
                                   : "Still waiting. Check the TV: allow this computer if it asks, or it may not be able to play this file.";
            default:
                if (Status is not { } s) return "Playing";
                var time = s.Duration > 0 ? $" · {Clock(s.Position)} of {Clock(s.Duration)}" : "";
                return s.State switch { "PLAYING" => "Playing" + time, "PAUSED_PLAYBACK" => "Paused" + time, "TRANSITIONING" => "Loading…" + time, _ => "Stopped" };
        }
    }

    /// go2tv's error, if it printed one (its screen is full of terminal escapes).
    public static string LastError(string log)
    {
        try
        {
            var clean = Regex.Replace(File.ReadAllText(log), @"\x1b(\[[0-9;?>]*[A-Za-z]|\][^\x07\x1b]*(\x07|\x1b\\)|[()][A-Z0-9])", "");
            var i = clean.IndexOf("Encountered error(s): ", StringComparison.Ordinal);
            return i < 0 ? "" : clean[(i + 22)..].Split('\n')[0].Trim();
        }
        catch { return ""; }
    }

    /// The video with `audio` as its default audio track (TVs play the default): a reflink clone next to the film
    /// (btrfs/XFS: shares the film's data, no extra space) with only the default-audio flags changed by mkvpropedit.
    /// MKV only; null when it can't be done and the caller falls back. Removed when the cast ends.
    static async Task<string?> WithAudioDefault(Item item, Track audio)
    {
        if (Paths.IsWindows || !item.Path.EndsWith(".mkv", StringComparison.OrdinalIgnoreCase)
            || Tools.Find("mkvpropedit") is not { } edit || Tools.Find("cp") is not { } cp) return null;
        // A hidden folder beside the film (the same file system, as a clone needs; scans skip hidden folders),
        // and the film's file name, because the TV shows the file name as the title.
        var dir = Path.Combine(Path.GetDirectoryName(item.Path)!, $".minicine-cast-{Guid.NewGuid():N}");
        try { Directory.CreateDirectory(dir); } catch { return null; }
        lock (clones) clones.Add(dir);
        var outFile = Path.Combine(dir, Path.GetFileName(item.Path));
        if ((await Tools.Run(cp, ["--reflink=always", item.Path, outFile], 30_000)).Code != 0) { RemoveClones(); return null; }
        var args = new List<string> { outFile };
        foreach (var t in item.AudioTracks) args.AddRange(["--edit", $"track:a{t.N}", "--set", $"flag-default={(t.N == audio.N ? 1 : 0)}"]);
        if ((await Tools.Run(edit, args, 60_000)).Code is not (0 or 1)) { RemoveClones(); return null; }   // 1 = warnings
        return outFile;
    }

    static readonly List<string> clones = [];
    static void RemoveClones()
    {
        lock (clones) { foreach (var d in clones) try { Directory.Delete(d, true); } catch { } clones.Clear(); }
    }

    /// Text subtitle track → plain .srt (`-c:s text`: TVs show styling markup as text). Picture subtitles can't be
    /// converted. Kept between casts, since reading a whole file for its subtitles takes a while.
    static async Task<string?> ExtractSubtitles(Item item, Track sub)
    {
        if (sub.Codec is not ("subrip" or "ass" or "ssa" or "mov_text" or "webvtt" or "text") || Tools.Find("ffmpeg") is not { } ff) return null;
        var dir = Path.Combine(Paths.Data, "cast"); Directory.CreateDirectory(dir);
        var outFile = Path.Combine(dir, $"{item.Id}-{item.Size}-s{sub.N}-plain.srt");
        if (new FileInfo(outFile) is { Exists: true, Length: > 0 }) return outFile;
        var tmp = Path.Combine(dir, Guid.NewGuid() + ".srt");
        await Tools.Run(ff, ["-v", "error", "-y", "-i", item.Path, "-map", $"0:s:{sub.N - 1}", "-c:s", "text", tmp], 180_000);
        if (new FileInfo(tmp) is not { Exists: true, Length: > 0 }) { try { File.Delete(tmp); } catch { } return null; }
        File.Move(tmp, outFile, overwrite: true);
        return outFile;
    }

    // ---------- keep awake (Windows; Linux holds systemd-inhibit around go2tv) ----------

    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);
    void KeepAwake(bool on)
    {
        if (!Paths.IsWindows) return;
        const uint ES_CONTINUOUS = 0x80000000, ES_SYSTEM_REQUIRED = 0x1;
        // Must be called from a thread that lives as long as the request: the UI thread.
        lib.Post(() => SetThreadExecutionState(on ? ES_CONTINUOUS | ES_SYSTEM_REQUIRED : ES_CONTINUOUS));
    }
}

/// SSDP discovery and the UPnP AVTransport calls Minicine makes itself.
public static class Ssdp
{
    const string Query = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n";
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(4) };

    /// Device description URLs from renderers that answer (multicast, plus each host — "ip" or "ip:port" — asked directly).
    public static async Task<IReadOnlyList<string>> SearchAsync(IReadOnlyList<string> hosts, double timeout = 3)
    {
        using var udp = new UdpClient(new IPEndPoint(IPAddress.Any, 0));
        var q = Encoding.ASCII.GetBytes(Query);
        var targets = new List<IPEndPoint> { new(IPAddress.Parse("239.255.255.250"), 1900) };
        foreach (var h in hosts)
        {
            var parts = h.Split(':');
            if (IPAddress.TryParse(parts[0], out var ip)) targets.Add(new IPEndPoint(ip, parts.Length > 1 && int.TryParse(parts[1], out var port) ? port : 1900));
        }
        for (var i = 0; i < 2; i++) foreach (var t in targets) try { await udp.SendAsync(q, t); } catch { }
        var found = new HashSet<string>();
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(timeout));
        try
        {
            while (true)
            {
                var r = await udp.ReceiveAsync(cts.Token);
                foreach (var line in Encoding.UTF8.GetString(r.Buffer).Split("\r\n"))
                    if (line.StartsWith("location:", StringComparison.OrdinalIgnoreCase)) found.Add(line[9..].Trim());
            }
        }
        catch (OperationCanceledException) { }
        catch (SocketException) { }
        return found.ToList();
    }

    static string? Tag(string x, string t)
    {
        var a = x.IndexOf($"<{t}>", StringComparison.Ordinal); if (a < 0) return null; a += t.Length + 2;
        var b = x.IndexOf($"</{t}>", a, StringComparison.Ordinal); return b < 0 ? null : x[a..b];
    }

    /// Reads a device description: its name, its AVTransport control URL, and whether it's a media renderer at all.
    public static async Task<TVDevice?> DescribeAsync(string location)
    {
        try
        {
            var x = await Http.GetStringAsync(location);
            if (!x.Contains("MediaRenderer")) return null;
            var url = new Uri(location);
            string? control = null;
            var svc = x.IndexOf("urn:schemas-upnp-org:service:AVTransport:", StringComparison.Ordinal);
            if (svc >= 0 && Tag(x[svc..], "controlURL") is { } rel)
                control = new Uri(Tag(x, "URLBase") is { } b && Uri.TryCreate(b, UriKind.Absolute, out var bu) ? bu : url, rel.Trim()).ToString();
            return new TVDevice(WebUtility.HtmlDecode(Tag(x, "friendlyName") ?? url.Host), location, control, Tag(x, "UDN"));
        }
        catch { return null; }
    }

    /// One AVTransport action; the reply body, or null if the TV didn't answer.
    public static async Task<string?> SoapAsync(string control, string action, string extra = "")
    {
        var body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
                   $"<s:Body><u:{action} xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID>{extra}</u:{action}></s:Body></s:Envelope>";
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Post, control) { Content = new StringContent(body, Encoding.UTF8) };
            req.Content.Headers.ContentType = new("text/xml") { CharSet = "utf-8" };
            req.Headers.TryAddWithoutValidation("SOAPACTION", $"\"urn:schemas-upnp-org:service:AVTransport:1#{action}\"");
            using var r = await Http.SendAsync(req);
            return await r.Content.ReadAsStringAsync();
        }
        catch { return null; }
    }

    public static async Task<TVStatus?> StatusAsync(string control)
    {
        static double Secs(string? s)
        {
            if (s is null) return 0;
            var p = s.Split('.')[0].Split(':');
            return p.Length == 3 && double.TryParse(p[0], out var h) && double.TryParse(p[1], out var m) && double.TryParse(p[2], out var sec) ? h * 3600 + m * 60 + sec : 0;
        }
        if (await SoapAsync(control, "GetTransportInfo") is not { } info || Tag(info, "CurrentTransportState") is not { } state) return null;
        var pos = await SoapAsync(control, "GetPositionInfo") ?? "";
        return new TVStatus(state, Tag(info, "CurrentTransportStatus") ?? "OK", Secs(Tag(pos, "RelTime")), Secs(Tag(pos, "TrackDuration")));
    }

    public static async Task<bool> SeekAsync(string control, double seconds)
    {
        var t = TimeSpan.FromSeconds((int)seconds);
        return (await SoapAsync(control, "Seek", $"<Unit>REL_TIME</Unit><Target>{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}</Target>"))?.Contains("SeekResponse") == true;
    }
}

/// Your place in what the TV is playing: gets the TV to the saved place, then keeps the saved place up to date.
/// Until the TV is there nothing is saved, or its first minutes would replace the place you want.
/// Mirrors CastPlace in macos/Sources/Minicine/Casting.swift.
public sealed class CastPlace
{
    public const int Attempts = 5;
    public enum Do { Nothing, Seek, Save, GaveUp }

    readonly double target;
    bool pending;
    int tries, wait;
    double saved;
    /// Below this nothing is saved: the TV started from the beginning although there was a place to go to.
    double floor;

    public CastPlace(double resume, double duration, bool canSeek)
    {
        var wanted = resume > 5 && (duration == 0 || resume < duration * 0.92);
        target = saved = resume;
        pending = wanted && canSeek;
        floor = wanted && !canSeek ? 60 : 1;
    }

    /// What to do about the TV's latest answer (every 2 s).
    public (Do What, double At) Next(string state, double position)
    {
        if (state is not ("PLAYING" or "PAUSED_PLAYBACK")) return (Do.Nothing, 0);
        if (pending)
        {
            // Seeks land on a keyframe, so a little early is there.
            if (tries > 0 && position >= target - Math.Min(15, target / 4)) pending = false;
            else if (state != "PLAYING") return (Do.Nothing, 0);          // LG refuses to seek while paused
            else if (wait > 0) { wait--; return (Do.Nothing, 0); }        // accepted: give it time to load
            else if (tries >= Attempts) { pending = false; floor = 60; return (Do.GaveUp, target); }
            else { tries++; wait = 2; return (Do.Seek, target); }
        }
        if (position <= floor || Math.Abs(position - saved) < 5) return (Do.Nothing, 0);
        saved = position;
        return (Do.Save, position);
    }

    /// The TV said no: ask again next time instead of waiting for it.
    public void Refused() => wait = 0;
}
