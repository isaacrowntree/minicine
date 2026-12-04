using System.Reflection;
using Reel;
using Reel.Linux;

// `reel play pioneer one` etc.: the app binary is also the reel command, which talks to the running Reel and exits.
if (ReelCommand.IsCommand(args)) return ReelCommand.Run(args);

// reel [--open-details <search> [--play-trailer]] [--play-first] [--tab home|movies|shows|videos] [--search <q>] [--no-focus]
// The flags are test hooks (screenshots, playback checks); a normal launch takes none.
string? Arg(string name) { var i = Array.IndexOf(args, name); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }
var opt = new Options(Arg("--open-details"), args.Contains("--play-first"), Arg("--tab"), Arg("--search"), args.Contains("--no-focus"),
    args.Contains("--play-trailer"));

Adw.Module.Initialize();   // loads GLib/GTK/Adw and their import resolvers
GLib.Functions.SetPrgname("reel");
GLib.Functions.SetApplicationName("Reel");
// One Reel: a second launch (e.g. a reel:// link opened from a browser or launcher) hands its link to the running
// one and exits. Runs with their own data folder (REEL_DATA, tests) or test flags stay separate instances.
var links = args.Where(a => a.StartsWith("reel://", StringComparison.OrdinalIgnoreCase)).ToArray();
var separate = Environment.GetEnvironmentVariable("REEL_DATA") is { Length: > 0 } || args.Any(a => a.StartsWith("--"));
var app = Adw.Application.New("com.isaacrowntree.Reel",
    Gio.ApplicationFlags.HandlesOpen | (separate ? Gio.ApplicationFlags.NonUnique : Gio.ApplicationFlags.DefaultFlags));
MainWindow? main = null;
Library? library = null;

app.OnStartup += (_, _) =>
{
    Adw.StyleManager.GetDefault().SetColorScheme(Adw.ColorScheme.ForceDark);
    var css = Gtk.CssProvider.New();
    using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("style.css")!)
    using (var r = new StreamReader(s)) css.LoadFromString(r.ReadToEnd());
    Gtk.StyleContext.AddProviderForDisplay(Gdk.Display.GetDefault()!, css, 600);
};

app.OnActivate += (_, _) => Start();

// reel://play?title=…, open, search?q=…, continue, pause, next, stop (Links in core). Arrives here in the running
// Reel, whether it was this launch or a later one that forwarded it.
app.OnOpen += (sender, a) =>
{
    // Only a launch by link opens the window; "pause" etc. leave a running Reel where it is.
    var first = main is null;
    if (first) Start();
    foreach (var f in a.Files)
        if (f.GetUri() is { } uri && library is { } lib) _ = HandleLink(lib, uri, first);
};

async Task HandleLink(Library lib, string uri, bool waitForScan)
{
    // A link that started Reel waits for the library, so "play" finds the title.
    for (var i = 0; waitForScan && !lib.Loaded && i < 300; i++) await Task.Delay(100);
    try { await Links.HandleAsync(lib, uri); } catch (Exception e) { lib.ShowToast(e.Message); }
}

void Start()
{
    if (main is not null) { main.Win.Present(); return; }
    // Created here, on the GTK main thread with GLib's SynchronizationContext installed, so Library.Changed
    // and every await continuation come back to this thread.
    var lib = new Library();
    library = lib;
    main = new MainWindow(app, lib, opt);

    void AppAction(string name, Action run, params string[] accels)
    {
        var a = Gio.SimpleAction.New(name, null);
        a.OnActivate += (_, _) => run();
        app.AddAction(a);
        if (accels.Length > 0) app.SetAccelsForAction("app." + name, accels);
    }
    AppAction("rescan", () => _ = lib.ScanAsync(), "<Control>r", "F5");
    AppAction("preferences", () => Preferences.Show(main.Win, lib), "<Control>comma");
    AppAction("quit", () => app.Quit(), "<Control>q");
    AppAction("about", () =>
    {
        var about = Adw.AboutDialog.New();
        about.SetApplicationName("Reel");
        about.SetApplicationIcon("video-x-generic");
        about.SetDeveloperName("Isaac Rowntree");
        about.SetVersion(Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "1.0");
        about.SetComments("A poster wall for the videos in your folders. Plays with mpv.");
        about.SetLicenseType(Gtk.License.MitX11);
        about.SetCopyright("© 2026 Isaac Rowntree · Zack Design");
        about.SetWebsite("https://zackdesign.biz");
        about.SetIssueUrl("https://github.com/isaacrowntree/reel/issues");
        about.AddLink("Source on GitHub", "https://github.com/isaacrowntree/reel");
        about.Present(main.Win);
    });
    AppAction("shortcuts", () => Shortcuts.Show(main.Win), "<Control>question");
    app.SetAccelsForAction("win.search", ["<Control>f"]);

    // Quitting: stop the TV before go2tv (Reel's child) is cut off mid-stream.
    app.OnShutdown += (_, _) => lib.Casting.StopForQuit();

    main.Win.Present();
    lib.Casting.Search();   // so Play on TV already lists the TVs when it is first opened
    _ = lib.StartAsync();
}

// GApplication sees only the links (the other flags are Reel's own test hooks, read above).
return app.RunWithSynchronizationContext(links.Length > 0 ? ["reel", .. links] : null);
