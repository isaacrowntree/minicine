using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Minicine;

/// Where Minicine keeps its data, and where it finds mpv/ffprobe, per OS.
public static class Paths
{
    public static readonly bool IsWindows = OperatingSystem.IsWindows();
    static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    public static readonly string Data = Ensure(Environment.GetEnvironmentVariable("MINICINE_DATA") is { Length: > 0 } custom ? custom
        : OldName.Move(IsWindows ? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
            : Environment.GetEnvironmentVariable("XDG_DATA_HOME") is { Length: > 0 } x ? x : Path.Combine(Home, ".local", "share"),
            IsWindows ? "Minicine" : "minicine"));
    public static readonly string Thumbs = Ensure(Path.Combine(Data, "thumbs"));
    public static readonly string Art = Ensure(Path.Combine(Data, "art"));
    public static readonly string WatchLater = Ensure(Path.Combine(Data, "watch_later"));
    public static readonly string Cache = Path.Combine(Data, "library-cache.json");
    public static readonly string State = Path.Combine(Data, "state.json");
    public static readonly string Settings = Path.Combine(Data, "settings.json");

    /// mpv's IPC endpoint: a named pipe on Windows, a Unix socket elsewhere (path must stay under ~104 chars).
    public static readonly string IpcServer = IsWindows ? @"\\.\pipe\minicine-mpv"
        : Path.Combine(Environment.GetEnvironmentVariable("XDG_RUNTIME_DIR") is { Length: > 0 } r ? r : Data, "minicine-mpv.sock");

    static string Ensure(string d) { Directory.CreateDirectory(d); return d; }

    public static string DefaultDownloads()
    {
        if (!IsWindows)
        {
            // XDG user dirs: XDG_DOWNLOAD_DIR="$HOME/Downloads"
            var f = Path.Combine(Environment.GetEnvironmentVariable("XDG_CONFIG_HOME") is { Length: > 0 } c ? c : Path.Combine(Home, ".config"), "user-dirs.dirs");
            if (File.Exists(f))
                foreach (var line in File.ReadAllLines(f))
                    if (line.StartsWith("XDG_DOWNLOAD_DIR=", StringComparison.Ordinal))
                        return line["XDG_DOWNLOAD_DIR=".Length..].Trim('"').Replace("$HOME", Home);
        }
        return Path.Combine(Home, "Downloads");
    }
}

public static class Tools
{
    static readonly Dictionary<string, string?> found = new();

    /// Finds an executable on PATH or in the usual install locations.
    public static string? Find(string name)
    {
        lock (found)
        {
            if (found.TryGetValue(name, out var hit)) return hit;
            var exe = Paths.IsWindows ? name + ".exe" : name;
            var dirs = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator).ToList();
            if (Paths.IsWindows)
            {
                var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
                var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                dirs.AddRange([Path.Combine(local, "Microsoft", "WinGet", "Links"), Path.Combine(home, "scoop", "shims"),
                               Path.Combine(pf, "mpv"), Path.Combine(pf, "mpv.net"), Path.Combine(local, "Programs", "mpv.net"),
                               @"C:\ProgramData\chocolatey\bin", AppContext.BaseDirectory]);
            }
            else dirs.AddRange(["/usr/bin", "/usr/local/bin", "/opt/homebrew/bin", "/snap/bin", AppContext.BaseDirectory]);
            hit = dirs.Where(d => d.Length > 0).Select(d => Path.Combine(d, exe)).FirstOrDefault(File.Exists);
            if (hit is not null) found[name] = hit;   // a tool installed while Minicine runs is found next time
            return hit;
        }
    }

    public static async Task<(string Out, int Code)> Run(string exe, IEnumerable<string> args, int timeoutMs = 60_000)
    {
        var psi = new ProcessStartInfo(exe) { RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true, UseShellExecute = false, CreateNoWindow = true };
        foreach (var a in args) psi.ArgumentList.Add(a);
        using var p = new Process { StartInfo = psi };
        try { p.Start(); } catch { return ("", -1); }
        p.StandardInput.Close();
        var outTask = p.StandardOutput.ReadToEndAsync();
        _ = p.StandardError.ReadToEndAsync();
        using var cts = new CancellationTokenSource(timeoutMs);
        try { await p.WaitForExitAsync(cts.Token); }
        catch (OperationCanceledException) { try { p.Kill(true); } catch { } return ("", -1); }
        return (await outTask, p.ExitCode);
    }

    /// Moves files/folders to the system Trash / Recycle Bin.
    public static async Task<bool> Trash(IEnumerable<string> paths)
    {
        if (Paths.IsWindows) return TrashWindows(paths);
        var gio = Find("gio");
        if (gio is null) return false;
        var ok = true;
        foreach (var p in paths) ok &= (await Run(gio, ["trash", p])).Code == 0;
        return ok;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SHFILEOPSTRUCT { public IntPtr hwnd; public uint wFunc; public string pFrom; public string? pTo; public ushort fFlags; public int fAnyOperationsAborted; public IntPtr hNameMappings; public string? lpszProgressTitle; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHFileOperation(ref SHFILEOPSTRUCT op);

    static bool TrashWindows(IEnumerable<string> paths)
    {
        const uint FO_DELETE = 3; const ushort FOF_ALLOWUNDO = 0x40, FOF_NOCONFIRMATION = 0x10, FOF_SILENT = 0x4;
        var op = new SHFILEOPSTRUCT { wFunc = FO_DELETE, pFrom = string.Join('\0', paths) + "\0\0", fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT };
        return SHFileOperation(ref op) == 0 && op.fAnyOperationsAborted == 0;
    }

    /// Shows the file in Explorer / the file manager.
    public static void Reveal(string path)
    {
        try
        {
            if (Paths.IsWindows) Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = false });
            else if (Find("dbus-send") is { } dbus)
                Process.Start(dbus, ["--session", "--dest=org.freedesktop.FileManager1", "--type=method_call", "/org/freedesktop/FileManager1",
                                     "org.freedesktop.FileManager1.ShowItems", $"array:string:file://{path}", "string:"]);
            else if (Find("xdg-open") is { } open) Process.Start(open, Path.GetDirectoryName(path)!);
        }
        catch { }
    }
}
