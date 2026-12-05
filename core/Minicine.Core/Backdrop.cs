using System.Text.Json;

namespace Minicine;

/// A backdrop from a popular film or show (Cinemeta's "top" lists, the same free source as Minicine's artwork; no key)
/// behind the empty screens, so an empty Minicine still looks like a place for films. The last one is kept on disk, so it
/// shows offline too. Mirrors macos/Sources/Minicine/Backdrop.swift.
public sealed class Backdrop
{
    public sealed record Photo(string Title, string ImdbId, string File)
    {
        public string Path => System.IO.Path.Combine(Paths.Art, File);
        public string Url => $"https://www.imdb.com/title/{ImdbId}/";
    }

    static readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(15) };
    static readonly string Saved = System.IO.Path.Combine(Paths.Data, "backdrop.json");
    readonly SynchronizationContext? ui = SynchronizationContext.Current;
    bool refreshed, loading;

    public static Backdrop Shared { get; } = new();
    /// The current photo (the saved one until a new one arrives).
    public Photo? Current { get; private set; }
    /// Raised on the UI thread when a new photo is ready.
    public event Action? Changed;

    Backdrop()
    {
        try { if (JsonSerializer.Deserialize<Photo>(File.ReadAllText(Saved), Library.Json) is { } p && File.Exists(p.Path)) Current = p; } catch { }
    }

    /// A new one once per launch.
    public async Task RefreshAsync()
    {
        if (refreshed || loading) return;
        loading = true;
        try
        {
            var type = Random.Shared.Next(2) == 0 ? "movie" : "series";
            using var doc = JsonDocument.Parse(await http.GetStringAsync($"https://v3-cinemeta.strem.io/catalog/{type}/top.json"));
            var metas = doc.RootElement.GetProperty("metas").EnumerateArray().ToList();
            foreach (var pick in metas.OrderBy(_ => Random.Shared.Next()).Take(4))
            {
                var id = pick.TryGetProperty("imdb_id", out var a) ? a.GetString() : pick.TryGetProperty("id", out var b) ? b.GetString() : null;
                if (id is null || !id.StartsWith("tt")) continue;
                byte[] data;
                try { data = await http.GetByteArrayAsync($"https://images.metahub.space/background/large/{id}/img"); } catch { continue; }
                if (data.Length < 20_000) continue;   // a placeholder, not a backdrop
                // A new file name each time, so image caches in the UIs never show the old one.
                var file = $"backdrop-{id}.jpg";
                await File.WriteAllBytesAsync(System.IO.Path.Combine(Paths.Art, file), data);
                var old = Current;
                var title = pick.TryGetProperty("name", out var n) ? Util.Text(n.GetString() ?? "") : "";
                Current = new Photo(title, id, file);
                await File.WriteAllTextAsync(Saved, JsonSerializer.Serialize(Current, Library.Json));
                if (old is not null && old.File != file) try { File.Delete(old.Path); } catch { }
                refreshed = true;
                if (ui is null) Changed?.Invoke(); else ui.Post(_ => Changed?.Invoke(), null);
                return;
            }
        }
        catch { }
        finally { loading = false; }
    }
}
