using System.Runtime.InteropServices;

[assembly: System.Runtime.Versioning.SupportedOSPlatform("linux")]

namespace Minicine.Linux;

/// Trailers and recaps: YouTube's embedded player in a WebKitGTK 6 web view (core TrailerPage), loaded with Minicine's
/// site as its base URL so YouTube sees a real origin. WebKitGTK is optional: without libwebkitgtk-6.0 Minicine runs
/// as before, just without trailers. Mirrors macos/Sources/Minicine/Trailer.swift.
static class Trailers
{
    /// How long the banner shows its artwork before the trailer fades in.
    public const uint BannerDelayMs = 4500;

    static bool? available;

    /// True when WebKitGTK 6 loads. Checked once, on first use.
    public static bool Available
    {
        get
        {
            if (available is { } a) return a;
            available = false;
            if (Environment.GetEnvironmentVariable("MINICINE_NO_WEBKIT") is { Length: > 0 }) return false;
            try
            {
                if (!NativeLibrary.TryLoad("libwebkitgtk-6.0.so.4", out _)) return false;
                // WebKit's web process runs in a bubblewrap sandbox; where that can't start (some containers), WebKit
                // aborts the whole app on the first page. Check first and go without trailers instead.
                if (Environment.GetEnvironmentVariable("WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS") is not { Length: > 0 } && !SandboxWorks())
                {
                    Console.Error.WriteLine("Trailers off: bubblewrap (WebKit's sandbox) can't run here");
                    return false;
                }
                Init();
                available = true;
            }
            catch (Exception e) { Console.Error.WriteLine($"Trailers off: WebKitGTK didn't load ({e.GetType().Name}: {e.Message})"); }
            return available.Value;
        }
    }

    static bool SandboxWorks()
    {
        try
        {
            var bwrap = new[] { "/usr/bin/bwrap", "/bin/bwrap", "/usr/libexec/webkitgtk-6.0/bwrap" }.FirstOrDefault(File.Exists);
            if (bwrap is null) return false;
            var psi = new System.Diagnostics.ProcessStartInfo(bwrap)
            { RedirectStandardError = true, RedirectStandardOutput = true, UseShellExecute = false };
            foreach (var a in new[] { "--ro-bind", "/", "/", "--unshare-user-try", "--unshare-pid", "--unshare-ipc", "--unshare-net", "--unshare-uts", "--", "true" })
                psi.ArgumentList.Add(a);
            using var p = System.Diagnostics.Process.Start(psi)!;
            if (!p.WaitForExit(3000)) { try { p.Kill(); } catch { } return false; }
            return p.ExitCode == 0;
        }
        catch { return false; }
    }

    // Separate method, so nothing from WebKit's assembly is touched before the native library is known to be there.
    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    static void Init() => WebKit.Module.Initialize();
}

/// One YouTube video playing in a web view. `cover` fills the box (cropping, no chrome) for the banner; otherwise
/// it fills the width on a black stage (a title's page). Reports "playing", "ended" and "error" through `State`.
/// Create only when Trailers.Available.
sealed class TrailerView
{
    public readonly Gtk.Widget Widget;
    public readonly string VideoId;
    public event Action<string>? State;
    readonly WebKit.WebView web;
    bool disposed;

    // In cover mode the 16:9 player is scaled up a little to fill a wider banner and crop letterboxing (as on the Mac).
    const string FullCss = "#p{position:absolute;inset:0;width:100%;height:100%}";
    const string CoverCss = "#p{position:absolute;top:50%;left:50%;width:max(100vw,177.78vh);height:max(56.25vw,100vh);" +
                            "transform:translate(-50%,-50%) scale(1.18);pointer-events:none;border:0}";

    // On a title's page: the full width, cropped evenly top and bottom, sitting a little above centre (as on the Mac).
    const string FillWidthCss = "#p{position:absolute;left:0;top:42%;width:100vw;height:56.25vw;transform:translateY(-50%);" +
                                "pointer-events:none;border:0}";

    /// `cover`: fill the box both ways (the banner); otherwise fill its width (a title's page).
    public TrailerView(string videoId, bool muted, bool cover)
    {
        VideoId = videoId;
        // WebKit autoplays only muted by default, so a video starts muted and the caller unmutes it once it plays.
        // (The autoplay policy is a construct-only property, and Gir.Core 0.7 can't pass construct properties:
        // ConstructArgument throws while marshalling the GValue.)
        web = WebKit.WebView.New();
        var s = web.GetSettings();
        s.SetMediaPlaybackRequiresUserGesture(false);
        s.SetMediaPlaybackAllowsInline(true);
        web.SetBackgroundColor(new Gdk.RGBA { Red = 0, Green = 0, Blue = 0, Alpha = 1 });
        var ucm = web.GetUserContentManager();
        ucm.OnScriptMessageReceived += (_, a) =>
        {
            if (disposed) return;
            var msg = a.Value.ToString() ?? "";
            Console.Error.WriteLine($"trailer {videoId}: {msg}");
            GLib.Functions.IdleAdd(0, () => { if (!disposed) State?.Invoke(msg); return false; });
        };
        ucm.RegisterScriptMessageHandler("minicine", null);
        var html = TrailerPage.Html(videoId, muted, !cover);
        html = html.Replace(FullCss, cover ? CoverCss : FillWidthCss);
        // Say which error (YouTube's code), for the log.
        html = html.Replace("onError:function(){post('error')}", "onError:function(e){post('error '+(e&&e.data))}");
        web.LoadHtml(html, TrailerPage.BaseUrl);
        web.SetHexpand(true); web.SetVexpand(true);
        web.SetCanTarget(false);
        web.SetCanFocus(false);
        Widget = web;
    }

    void Js(string script)
    {
        if (disposed) return;
        try { _ = web.EvaluateJavascriptAsync(script); } catch { }
    }

    public void SetMuted(bool muted) => Js($"setMuted({(muted ? "true" : "false")})");
    public void Pause() => Js("pause()");
    public void Play() => Js("play()");

    /// Stops the video and blanks the page. The caller removes the widget.
    public void Stop()
    {
        if (disposed) return;
        Js("pause()");
        disposed = true;
        try { web.StopLoading(); web.LoadHtml("", null); } catch { }
    }
}

