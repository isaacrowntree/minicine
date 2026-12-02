namespace Reel.Linux;

/// Decodes images off the UI thread (scaled to the size they're shown at) and caches the textures by path and width.
static class Images
{
    static readonly Dictionary<string, Gdk.Texture> cache = [];
    static readonly Dictionary<string, Task<Gdk.Texture?>> pending = [];

    public static bool TryGet(string path, int width, out Gdk.Texture tex) => cache.TryGetValue($"{path}|{width}", out tex!);

    /// Call on the UI thread; the decode runs on the thread pool and the result comes back here.
    public static Task<Gdk.Texture?> LoadAsync(string path, int width)
    {
        var key = $"{path}|{width}";
        if (cache.TryGetValue(key, out var hit)) return Task.FromResult<Gdk.Texture?>(hit);
        if (pending.TryGetValue(key, out var job)) return job;
        job = Load(key, path, width);
        pending[key] = job;
        return job;
    }

    static async Task<Gdk.Texture?> Load(string key, string path, int width)
    {
        try
        {
            var tex = await Task.Run(() =>
            {
                try
                {
                    if (!File.Exists(path)) return null;
                    var pb = width > 0 ? GdkPixbuf.Pixbuf.NewFromFileAtScale(path, width, -1, true) : GdkPixbuf.Pixbuf.NewFromFile(path);
                    return pb is null ? null : Gdk.Texture.NewForPixbuf(pb);
                }
                catch { return null; }
            });
            if (tex is not null) cache[key] = tex;
            return tex;
        }
        finally { pending.Remove(key); }
    }

    /// Where a title's artwork comes from: its backdrop, else a frame from the file.
    public static (string Key, Func<Task<string?>> Source) ArtFor(Item item, Meta? meta, bool preferFrame = false)
    {
        if (!preferFrame && meta?.BackdropPath is { } b && File.Exists(b)) return ("file:" + b, () => Task.FromResult<string?>(b));
        return ("thumb:" + item.Id, () => Library.ThumbnailAsync(item));
    }

    public static (string Key, Func<Task<string?>> Source) StillFor(Item item, EpisodeMeta? ep)
    {
        if (ep?.Still is { Length: > 0 } url)
            return ("still:" + url, async () => await Library.StillAsync(url) ?? await Library.ThumbnailAsync(item));
        return ArtFor(item, null, true);
    }
}

/// A fixed-size, rounded picture that fills (cover) its box. The picture is an overlay child, so the image's own
/// size never changes the layout; it fades in once decoded.
sealed class Art
{
    public readonly Gtk.Overlay Root;
    readonly Gtk.Box sizer;
    public readonly Gtk.Picture Pic;
    string? key;
    readonly int decodeWidth;
    public event Action<Gdk.Texture>? Loaded;

    public Art(int w, int h, int decodeWidth, string css = "art", Gtk.ContentFit fit = Gtk.ContentFit.Cover)
    {
        this.decodeWidth = decodeWidth;
        sizer = Gtk.Box.New(Gtk.Orientation.Horizontal, 0);
        sizer.SetSizeRequest(w, h);
        Root = Gtk.Overlay.New();
        Root.SetChild(sizer);
        Root.AddCssClass(css);
        Root.SetOverflow(Gtk.Overflow.Hidden);
        Pic = Gtk.Picture.New();
        Pic.SetContentFit(fit);
        Pic.SetCanShrink(true);
        Pic.AddCssClass("art-pic");
        Pic.SetCanTarget(false);
        Root.AddOverlay(Pic);
    }

    public void SetSize(int w, int h) => sizer.SetSizeRequest(w, h);

    public void Add(Gtk.Widget w) => Root.AddOverlay(w);

    public void Load((string Key, Func<Task<string?>> Source) art) => Load(art.Key, art.Source);

    public async void Load(string? k, Func<Task<string?>> source)
    {
        if (k == key) return;
        key = k;
        if (k is null) { Pic.SetPaintable(null); Pic.RemoveCssClass("loaded"); return; }
        try
        {
            var path = await source();
            if (key != k) return;
            if (path is null) return;
            if (Images.TryGet(path, decodeWidth, out var hit)) { Show(hit, false); return; }
            Pic.RemoveCssClass("loaded");
            var tex = await Images.LoadAsync(path, decodeWidth);
            if (key != k || tex is null) return;
            Show(tex, true);
        }
        catch { }
    }

    void Show(Gdk.Texture tex, bool fade)
    {
        Pic.SetPaintable(tex);
        if (!fade) Pic.AddCssClass("instant");
        Pic.AddCssClass("loaded");
        Loaded?.Invoke(tex);
    }
}
