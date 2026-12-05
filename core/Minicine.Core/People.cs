using System.Text.Json;

namespace Minicine;

/// A person from the cast or crew, looked up by name on IMDb's public suggestion service (no key): their IMDb page,
/// photo and what they're known for. Mirrors macos/Sources/Minicine/People.swift. Sends only the person's name.
public sealed record Person(string Name, string? ImdbId, string? KnownFor, string? Photo)
{
    public string? Url => ImdbId is { Length: > 0 } id ? $"https://www.imdb.com/name/{id}/" : null;
    /// The photo on disk (in Paths.Art), if there is one.
    public string? PhotoPath => Photo is null ? null : Path.Combine(Paths.Art, Photo);
}

/// Cached on disk (people.json, photos in art/), so hover cards work offline. Changed fires on the UI thread.
public sealed class People
{
    static readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(10) };
    static readonly string File_ = Path.Combine(Paths.Data, "people.json");
    readonly SynchronizationContext? ui = SynchronizationContext.Current;
    readonly Dictionary<string, Person> people;
    readonly HashSet<string> loading = [];

    public static People Shared { get; } = new();
    public event Action<Person>? Changed;

    People()
    {
        try { people = JsonSerializer.Deserialize<Dictionary<string, Person>>(File.ReadAllText(File_), Library.Json) ?? []; }
        catch { people = []; }
    }

    public Person? Get(string name) { lock (people) return people.GetValueOrDefault(name); }

    /// The person, from disk or IMDb. Null when IMDb can't be reached.
    public async Task<Person?> LoadAsync(string name)
    {
        lock (people) { if (people.TryGetValue(name, out var p)) return p; if (!loading.Add(name)) return null; }
        try
        {
            var p = await LookupAsync(name);
            if (p is null) return null;
            lock (people)
            {
                people[name] = p;
                try { File.WriteAllText(File_, JsonSerializer.Serialize(people, Library.Json)); } catch { }
            }
            if (ui is null) Changed?.Invoke(p); else ui.Post(_ => Changed?.Invoke(p), null);
            return p;
        }
        finally { lock (people) loading.Remove(name); }
    }

    static async Task<Person?> LookupAsync(string name)
    {
        try
        {
            using var doc = JsonDocument.Parse(await http.GetStringAsync($"https://v3.sg.media-imdb.com/suggestion/x/{Uri.EscapeDataString(name)}.json"));
            if (!doc.RootElement.TryGetProperty("d", out var d) || d.ValueKind != JsonValueKind.Array) return new Person(name, null, null, null);
            static string? S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            // People only (nm…); the exact name first.
            var names = d.EnumerateArray().Where(r => S(r, "id")?.StartsWith("nm") == true).ToList();
            if (names.Count == 0) return new Person(name, null, null, null);
            var r = names.FirstOrDefault(x => string.Equals(S(x, "l"), name, StringComparison.OrdinalIgnoreCase));
            if (r.ValueKind == JsonValueKind.Undefined) r = names[0];
            var id = S(r, "id")!;
            string? photo = null;
            if (r.TryGetProperty("i", out var i) && S(i, "imageUrl") is { } img)
            {
                // IMDb image URLs take size options before the extension.
                try
                {
                    var data = await http.GetByteArrayAsync(img.Replace(".jpg", "._V1_QL80_UX360_.jpg"));
                    if (data.Length > 1000) { photo = $"person-{id}.jpg"; await File.WriteAllBytesAsync(Path.Combine(Paths.Art, photo), data); }
                }
                catch { }
            }
            return new Person(name, id, S(r, "s"), photo);
        }
        catch { return null; }
    }
}
