using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using Minicine;

namespace MinicineWin;

/// A YouTube video (trailer or recap) in a WebView2, through TrailerPage's embed page. The web view is created only when
/// something plays and disposed when it stops. YouTube refuses embeds from a page with no origin (error 153), so the page
/// is served as TrailerPage.BaseUrl + "trailer.html" from WebResourceRequested rather than with NavigateToString.
/// The composition control draws inside WPF's own visual tree, so it fades, clips and sits under the banner's text.
/// Raises State with "playing", "ended" or "error". Without the WebView2 runtime it just reports "error".
sealed class TrailerView : Grid
{
    static Task<CoreWebView2Environment?>? environment;
    static bool? runtime;

    WebView2CompositionControl? web;
    int generation;
    bool muted, hidden;

    /// Banner mode: fill the area, cropping YouTube's 16:9 frame, instead of fitting inside it.
    public bool Cover { get; init; }
    /// Details mode: the player fills the width on a black stage, a little above centre, cropped evenly top and bottom,
    /// with the stage's top faded into the panel (like the Mac's details trailer).
    public bool Stage { get; init; }

    // Added after TrailerPage's own style, so it wins: the iframe (YT.Player replaces #p) at 100% width, 16:9,
    // centred on 42% of the height; leftover letterbox falls into the black body. Panel colour = Ui.PanelColor.
    const string StageCss = "<style>html,body{background:#000}" +
        "#p{inset:auto;left:0;top:42%;width:100%;height:56.25vw;transform:translateY(-50%)}" +
        "body::after{content:'';position:absolute;left:0;right:0;top:0;height:12%;z-index:2;pointer-events:none;" +
        "background:linear-gradient(to bottom,rgba(22,22,26,1),rgba(22,22,26,0))}</style></head>";
    public event Action<string>? State;
    public bool IsPlaying => web is not null;

    /// Whether the WebView2 runtime is installed (checked once).
    public static bool Available
    {
        get
        {
            if (runtime is { } r) return r;
            try { runtime = CoreWebView2Environment.GetAvailableBrowserVersionString() is { Length: > 0 }; }
            catch { runtime = false; }
            return runtime.Value;
        }
    }

    public TrailerView()
    {
        ClipToBounds = true;
        SizeChanged += (_, _) => Fit();
        Loaded += (_, _) =>
        {
            if (Window.GetWindow(this) is { } w) { w.StateChanged -= OnWindowState; w.StateChanged += OnWindowState; }
        };
        Unloaded += (_, _) =>
        {
            if (Window.GetWindow(this) is { } w) w.StateChanged -= OnWindowState;
        };
    }

    static Task<CoreWebView2Environment?> Environment() => environment ??= Create();

    static async Task<CoreWebView2Environment?> Create()
    {
        if (!Available) return null;
        try
        {
            // Trailers chosen with a click play with sound straight away; the banner's are muted anyway.
            var options = new CoreWebView2EnvironmentOptions("--autoplay-policy=no-user-gesture-required");
            return await CoreWebView2Environment.CreateAsync(null, Path.Combine(Paths.Data, "WebView2"), options);
        }
        catch (Exception e) { App.Log(e); runtime = false; return null; }
    }

    /// Plays a YouTube video: muted (the banner) or with sound, with or without YouTube's controls.
    public async void Play(string videoId, bool muted, bool controls)
    {
        Stop();
        var token = ++generation;
        this.muted = muted;
        var env = await Environment();
        if (token != generation) return;
        if (env is null) { State?.Invoke("error"); return; }

        var w = new WebView2CompositionControl { DefaultBackgroundColor = System.Drawing.Color.Black };
        web = w;
        Children.Add(w);
        Fit();
        try { await w.EnsureCoreWebView2Async(env); }
        catch (Exception e)
        {
            App.Log(e);
            if (token == generation) { Stop(); State?.Invoke("error"); }
            return;
        }
        if (token != generation || w.CoreWebView2 is not { } core) return;      // stopped meanwhile

        core.Settings.AreDefaultContextMenusEnabled = false;
        core.Settings.AreDevToolsEnabled = false;
        core.Settings.IsStatusBarEnabled = false;
        core.Settings.IsZoomControlEnabled = false;
        core.Settings.AreBrowserAcceleratorKeysEnabled = false;
        core.AddWebResourceRequestedFilter(TrailerPage.BaseUrl + "trailer.html*", CoreWebView2WebResourceContext.Document);
        core.WebResourceRequested += (_, a) =>
        {
            var q = System.Web.HttpUtility.ParseQueryString(new Uri(a.Request.Uri).Query);
            var html = TrailerPage.Html(q["v"] ?? "", q["m"] == "1", q["c"] == "1");
            if (q["s"] == "1") html = html.Replace("</head>", StageCss);
            a.Response = env.CreateWebResourceResponse(new MemoryStream(Encoding.UTF8.GetBytes(html)), 200, "OK", "Content-Type: text/html; charset=utf-8");
        };
        core.WebMessageReceived += (_, a) =>
        {
            string m;
            try { m = a.TryGetWebMessageAsString(); } catch { return; }
            if (token == generation) State?.Invoke(m);
        };
        // Links out of the player (the YouTube logo, "Watch on YouTube") open in the browser, never in here.
        core.NewWindowRequested += (_, a) => { a.Handled = true; Ui.OpenUrl(a.Uri); };
        core.NavigationStarting += (_, a) =>
        {
            if (a.Uri.StartsWith(TrailerPage.BaseUrl + "trailer.html", StringComparison.Ordinal)) return;
            a.Cancel = true;
            Ui.OpenUrl(a.Uri);
        };
        core.Navigate($"{TrailerPage.BaseUrl}trailer.html?v={Uri.EscapeDataString(videoId)}&m={(muted ? 1 : 0)}&c={(controls ? 1 : 0)}&s={(Stage ? 1 : 0)}");
    }

    public bool Muted
    {
        get => muted;
        set { muted = value; Script(value ? "setMuted(true)" : "setMuted(false)"); }
    }

    /// Stops and disposes the web view (sound stops at once).
    public void Stop()
    {
        generation++;
        if (web is null) return;
        var w = web;
        web = null;
        Children.Remove(w);
        try { w.Dispose(); } catch (Exception e) { App.Log(e); }
    }

    void Script(string js)
    {
        if (web?.CoreWebView2 is { } core) _ = core.ExecuteScriptAsync(js);
    }

    // Paused while Minicine is minimised, like the Mac pauses when its window can't be seen.
    void OnWindowState(object? sender, EventArgs e)
    {
        if (sender is not Window w || web is null) return;
        var min = w.WindowState == WindowState.Minimized;
        if (min == hidden) return;
        hidden = min;
        Script(min ? "pause()" : "play()");
    }

    void Fit()
    {
        if (web is null) return;
        if (!Cover || ActualWidth <= 0 || ActualHeight <= 0)
        {
            web.Width = double.NaN; web.Height = double.NaN;
            web.HorizontalAlignment = HorizontalAlignment.Stretch; web.VerticalAlignment = VerticalAlignment.Stretch;
            return;
        }
        // Cover: a 16:9 frame at least as big as the area, centred; the overflow is clipped.
        var w = Math.Max(ActualWidth, ActualHeight * 16 / 9);
        web.Width = Math.Ceiling(w);
        web.Height = Math.Ceiling(w * 9 / 16);
        web.HorizontalAlignment = HorizontalAlignment.Center;
        web.VerticalAlignment = VerticalAlignment.Center;
    }
}
