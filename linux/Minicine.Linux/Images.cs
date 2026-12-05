namespace Minicine.Linux;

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

/// The artwork's average colour, a little more saturated and kept in a usable brightness range (Motion.swift Ambient).
static class Ambient
{
    static readonly Dictionary<string, (double R, double G, double B)> cache = [];

    public static async Task<(double R, double G, double B)?> OfAsync(string path)
    {
        if (cache.TryGetValue(path, out var hit)) return hit;
        var c = await Task.Run(() => Compute(path));
        if (c is { } v) cache[path] = v;
        return c;
    }

    [System.Runtime.InteropServices.DllImport("libgdk_pixbuf-2.0.so.0")]
    static extern IntPtr gdk_pixbuf_read_pixels(IntPtr pixbuf);

    static (double, double, double)? Compute(string path)
    {
        try
        {
            var pb = GdkPixbuf.Pixbuf.NewFromFileAtScale(path, 32, 18, false);
            if (pb is null) return null;
            int w = pb.GetWidth(), h = pb.GetHeight(), stride = pb.GetRowstride(), n = pb.GetNChannels();
            // Gir.Core has no byte access to a pixbuf's pixels; read them directly (RGB(A), rows `stride` apart).
            var ptr = gdk_pixbuf_read_pixels(pb.Handle.DangerousGetHandle());
            if (ptr == IntPtr.Zero) return null;
            var data = new byte[stride * (h - 1) + w * n];
            System.Runtime.InteropServices.Marshal.Copy(ptr, data, 0, data.Length);
            double r = 0, g = 0, b = 0; var count = 0;
            for (var y = 0; y < h; y++)
                for (var x = 0; x < w; x++)
                {
                    var i = y * stride + x * n;
                    if (i + 2 >= data.Length) continue;
                    r += data[i]; g += data[i + 1]; b += data[i + 2]; count++;
                }
            if (count == 0) return null;
            r /= count * 255.0; g /= count * 255.0; b /= count * 255.0;
            // To HSB, push saturation and brightness, back to RGB.
            var max = Math.Max(r, Math.Max(g, b)); var min = Math.Min(r, Math.Min(g, b));
            var d = max - min;
            var hue = d == 0 ? 0 : max == r ? ((g - b) / d % 6) : max == g ? (b - r) / d + 2 : (r - g) / d + 4;
            hue = (hue * 60 + 360) % 360;
            var sat = max == 0 ? 0 : d / max;
            sat = Math.Min(0.85, sat * 1.5 + 0.08);
            var val = Math.Min(0.75, Math.Max(0.38, max * 1.5));
            var c = val * sat; var xx = c * (1 - Math.Abs(hue / 60 % 2 - 1)); var m = val - c;
            var (r1, g1, b1) = hue switch
            {
                < 60 => (c, xx, 0.0), < 120 => (xx, c, 0.0), < 180 => (0.0, c, xx),
                < 240 => (0.0, xx, c), < 300 => (xx, 0.0, c), _ => (c, 0.0, xx),
            };
            return (r1 + m, g1 + m, b1 + m);
        }
        catch { return null; }
    }

    public static string Css((double R, double G, double B) c, double alpha = 1) =>
        FormattableString.Invariant($"rgba({(int)(c.R * 255)},{(int)(c.G * 255)},{(int)(c.B * 255)},{alpha:0.###})");
}

/// A title's page is a full page (not a dialog), so instead of a glow around it the page takes the artwork's colour:
/// the panel is tinted a little (as on the Mac) and a soft wash of the colour falls from the top. One provider,
/// rewritten for whichever page is open.
static class AmbientWash
{
    static Gtk.CssProvider? provider;
    static string? key;

    public static async Task SetAsync((string Key, Func<Task<string?>> Source) art)
    {
        if (art.Key == key) return;
        key = art.Key;
        string? path;
        try { path = await art.Source(); } catch { return; }
        if (path is null || key != art.Key) return;
        if (await Ambient.OfAsync(path) is not { } c || key != art.Key) return;
        Apply(c);
    }

    static void Apply((double R, double G, double B) c)
    {
        if (Gdk.Display.GetDefault() is not { } display) return;
        if (provider is null)
        {
            provider = Gtk.CssProvider.New();
            Gtk.StyleContext.AddProviderForDisplay(display, provider, 601);
        }
        // minicine_panel #16161a mixed 9% with the colour.
        (double R, double G, double B) panel = (0x16 / 255.0, 0x16 / 255.0, 0x1a / 255.0);
        var mixed = (panel.R * 0.91 + c.R * 0.09, panel.G * 0.91 + c.G * 0.09, panel.B * 0.91 + c.B * 0.09);
        // Where the banner meets the page, the page is the tint plus the top of the wash.
        const double Wash = 0.14;
        var edge = (mixed.Item1 * (1 - Wash) + c.R * Wash, mixed.Item2 * (1 - Wash) + c.G * Wash, mixed.Item3 * (1 - Wash) + c.B * Wash);
        string P(double a) => Ambient.Css(mixed, a);
        string E(double a) => Ambient.Css(edge, a);
        provider.LoadFromString($$"""
            toolbarview.detail, .detail { background-color: {{P(1)}}; transition: background-color 600ms ease-out; }
            .detail-wash { background-image: linear-gradient(to bottom, {{Ambient.Css(c, Wash)}}, {{Ambient.Css(c, 0.05)}} 500px, {{Ambient.Css(c, 0)}} 900px); }
            .detail-art { background-color: {{P(1)}}; }
            .video-fade { background: linear-gradient(to bottom, {{P(1)}}, {{P(0)}} 16%); }
            .detail-grad-v { background: linear-gradient(to top, {{E(1)}}, {{E(0.6)}} 25%, {{E(0)}} 60%); }
            .detail-grad-h { background: linear-gradient(to right, {{P(0.7)}}, {{P(0)}} 55%); }
            """);
    }
}
