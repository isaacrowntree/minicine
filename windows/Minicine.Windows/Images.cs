using System.IO;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using Minicine;

namespace MinicineWin;

/// Decodes images off the UI thread (BitmapImage, OnLoad, frozen) and caches them by path and decode width.
/// Everything here is called on the UI thread; only the decode itself runs on the thread pool.
static class Images
{
    static readonly Dictionary<string, Task<BitmapSource?>> decoded = [];
    static double dpi = 1;

    public static void SetDpi(double scale) => dpi = Math.Max(1, scale);

    /// Pixel width to decode at for an element `dip` wide, rounded up so nearby sizes share one cached bitmap.
    public static int PixelsFor(double dip) => (int)Math.Min(1920, Math.Ceiling(dip * dpi / 160) * 160);

    public static Task<BitmapSource?> Load(string path, int decodeWidth)
    {
        var key = $"{decodeWidth}|{path}";
        if (decoded.TryGetValue(key, out var t)) return t;
        if (decoded.Count > 800) foreach (var k in decoded.Where(kv => kv.Value.IsCompleted).Select(kv => kv.Key).Take(400).ToList()) decoded.Remove(k);
        t = Task.Run(() => Decode(path, decodeWidth));
        decoded[key] = t;
        _ = t.ContinueWith(r => { if (r.Result is null) Forget(key, r); }, TaskScheduler.FromCurrentSynchronizationContext());
        return t;
    }

    static void Forget(string key, Task<BitmapSource?> t) { if (decoded.TryGetValue(key, out var cur) && cur == t) decoded.Remove(key); }

    static BitmapSource? Decode(string path, int decodeWidth)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var bytes = File.ReadAllBytes(path);      // read fully: never hold the file open
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            bmp.StreamSource = new MemoryStream(bytes);
            if (decodeWidth > 0) bmp.DecodePixelWidth = decodeWidth;
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch { return null; }
    }

    /// Shows the picture for `key` in `img`: immediately when already decoded, else once `resolve` finds the file and it decodes.
    /// A later call with a different key wins (the image's Tag holds the key it should show).
    public static async void Show(Image img, string key, Func<Task<string?>> resolve, int decodeWidth, bool fade = true)
    {
        if (img.Tag as string == key) return;      // already showing it, or still loading it (never retry a failed frame grab in a loop)
        img.Tag = key;
        if (known.TryGetValue(key, out var path) && decoded.TryGetValue($"{decodeWidth}|{path}", out var ready) && ready.IsCompletedSuccessfully && ready.Result is { } hit)
        {
            img.BeginAnimation(System.Windows.UIElement.OpacityProperty, null);
            img.Opacity = 1;
            img.Source = hit;
            return;
        }
        img.Source = null;
        try
        {
            var p = await resolve();
            if (p is null || img.Tag as string != key) return;
            known[key] = p;
            var bmp = await Load(p, decodeWidth);
            if (bmp is null || img.Tag as string != key) return;
            img.Source = bmp;
            if (fade) { img.Opacity = 0; Ui.Fade(img, 1, 250); }
        }
        catch (Exception e) { App.Log(e); }
    }

    static readonly Dictionary<string, string> known = [];

    // ---------- the pictures Minicine shows ----------

    /// The 16:9 picture for a title: the Cinemeta backdrop if there is one, else a frame from the video.
    public static void Artwork(Image img, Item item, Meta? meta, double dipWidth, bool preferFrame = false)
    {
        if (!preferFrame && meta?.BackdropPath is { } b && File.Exists(b))
            Show(img, "art:" + b, () => Task.FromResult<string?>(b), PixelsFor(dipWidth));
        else
            Show(img, "thumb:" + item.Id, () => Library.ThumbnailAsync(item), PixelsFor(dipWidth));
    }

    /// Episode still from Cinemeta, else a frame.
    public static void Episode(Image img, Item item, string? stillUrl, double dipWidth)
    {
        if (stillUrl is { Length: > 0 } url)
            Show(img, "still:" + url, async () => await Library.StillAsync(url) ?? await Library.ThumbnailAsync(item), PixelsFor(dipWidth));
        else
            Show(img, "thumb:" + item.Id, () => Library.ThumbnailAsync(item), PixelsFor(dipWidth));
    }

    public static void Logo(Image img, string path) => Show(img, "logo:" + path, () => Task.FromResult<string?>(path), 0);

    // ---------- pictures from the web (video thumbnails), kept for the session ----------

    static readonly System.Net.Http.HttpClient http = new() { Timeout = TimeSpan.FromSeconds(15) };
    static readonly Dictionary<string, Task<BitmapSource?>> web = [];

    /// Shows a picture from a URL (YouTube thumbnails), downloaded and decoded off the UI thread.
    public static async void Web(Image img, string url, double dipWidth)
    {
        img.Tag = url;
        if (!web.TryGetValue(url, out var t))
        {
            var width = PixelsFor(dipWidth);
            web[url] = t = Task.Run(async () =>
            {
                try
                {
                    var bytes = await http.GetByteArrayAsync(url);
                    var bmp = new BitmapImage();
                    bmp.BeginInit();
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.StreamSource = new MemoryStream(bytes);
                    bmp.DecodePixelWidth = width;
                    bmp.EndInit();
                    bmp.Freeze();
                    return (BitmapSource?)bmp;
                }
                catch { return null; }
            });
        }
        var done = t.IsCompleted;
        var result = await t;
        if (result is null || img.Tag as string != url) return;
        img.Source = result;
        if (!done) { img.Opacity = 0; Ui.Fade(img, 1, 250); }
    }

    // ---------- ambient colour (the glow around the details panel) ----------

    static readonly Dictionary<string, System.Windows.Media.Color> ambient = [];

    /// The average colour of a title's artwork, a little brightened, like the Mac's Ambient.color. Null if it can't be read.
    public static async Task<System.Windows.Media.Color?> AmbientAsync(Item item, Meta? meta)
    {
        var path = meta?.BackdropPath is { } b && File.Exists(b) ? b : await Library.ThumbnailAsync(item);
        if (path is null) return null;
        if (ambient.TryGetValue(path, out var known)) return known;
        var bmp = await Load(path, 64);
        if (bmp is null) return null;
        var c = await Task.Run(() => Average(bmp));
        if (c is { } v) ambient[path] = v;
        return c;
    }

    static System.Windows.Media.Color? Average(BitmapSource src)
    {
        try
        {
            var bgra = new FormatConvertedBitmap(src, System.Windows.Media.PixelFormats.Bgra32, null, 0);
            int w = bgra.PixelWidth, h = bgra.PixelHeight;
            if (w == 0 || h == 0) return null;
            var px = new byte[w * h * 4];
            bgra.CopyPixels(px, w * 4, 0);
            double r = 0, g = 0, b = 0;
            for (var i = 0; i < px.Length; i += 4) { b += px[i]; g += px[i + 1]; r += px[i + 2]; }
            var n = w * h * 255.0;
            r /= n; g /= n; b /= n;
            // As on the Mac (Motion.swift Ambient): the average, more saturated, kept in a usable brightness range.
            var max = Math.Max(r, Math.Max(g, b)); var min = Math.Min(r, Math.Min(g, b));
            var hue = 0.0;
            if (max > min)
            {
                var d = max - min;
                hue = max == r ? (g - b) / d % 6 : max == g ? (b - r) / d + 2 : (r - g) / d + 4;
                hue = (hue * 60 + 360) % 360;
            }
            var sat = max > 0 ? (max - min) / max : 0;
            sat = Math.Min(0.85, sat * 1.5 + 0.08);
            var val = Math.Min(0.75, Math.Max(0.38, max * 1.5));
            return FromHsv(hue, sat, val);
        }
        catch { return null; }
    }

    static System.Windows.Media.Color FromHsv(double h, double s, double v)
    {
        var c = v * s; var x = c * (1 - Math.Abs(h / 60 % 2 - 1)); var m = v - c;
        var (r, g, b) = h < 60 ? (c, x, 0.0) : h < 120 ? (x, c, 0.0) : h < 180 ? (0.0, c, x) : h < 240 ? (0.0, x, c) : h < 300 ? (x, 0.0, c) : (c, 0.0, x);
        static byte B(double d) => (byte)Math.Round(Math.Clamp(d, 0, 1) * 255);
        return System.Windows.Media.Color.FromRgb(B(r + m), B(g + m), B(b + m));
    }
}
