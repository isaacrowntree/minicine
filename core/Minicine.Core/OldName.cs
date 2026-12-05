namespace Minicine;

/// Minicine was called Reel until December 2026. The first start after the rename moves Reel's data folder
/// (`%LOCALAPPDATA%\Reel`, `$XDG_DATA_HOME/reel`: settings, cache, state, artwork) to Minicine's. Never with
/// MINICINE_DATA (tests use scratch data), and never over a Minicine folder that already exists.
static class OldName
{
    public static string Move(string parent, string name)
    {
        var dir = Path.Combine(parent, name);
        var old = Path.Combine(parent, OperatingSystem.IsWindows() ? "Reel" : "reel");
        try
        {
            if (Directory.Exists(old) && !Directory.Exists(dir))
            {
                Directory.Move(old, dir);
                foreach (var s in new[] { "reel-mpv.sock", "reel-control.sock" })
                    File.Delete(Path.Combine(dir, s));
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Console.Error.WriteLine($"Minicine: couldn't move Reel's data: {e.Message}");
        }
        return dir;
    }
}
