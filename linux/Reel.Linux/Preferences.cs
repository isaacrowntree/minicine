using System.Text.Json;

namespace Reel.Linux;

/// Preferences: library folders, autoplay, player path, remembered track choices.
static class Preferences
{
    static bool EnvRoots => Environment.GetEnvironmentVariable("REEL_DIRS") is { Length: > 0 };

    /// Library.SaveSettings writes Settings.Roots, which REEL_DIRS replaces for the run; keep the saved folders on disk.
    public static void Save(Library lib)
    {
        if (!EnvRoots) { lib.SaveSettings(); return; }
        List<string>? saved = null;
        try
        {
            if (File.Exists(Paths.Settings))
                saved = JsonSerializer.Deserialize<Settings>(File.ReadAllText(Paths.Settings), Library.Json)?.Roots;
        }
        catch { }
        var run = lib.Settings.Roots;
        lib.Settings.Roots = saved ?? [];
        try { lib.SaveSettings(); } finally { lib.Settings.Roots = run; }
    }

    static string Home(string p) => p.Replace(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "~");

    public static void Show(Gtk.Window parent, Library lib)
    {
        var dlg = Adw.PreferencesDialog.New();
        dlg.SetTitle("Preferences");
        var page = Adw.PreferencesPage.New();
        page.SetTitle("General");
        page.SetIconName("emblem-system-symbolic");

        // Folders
        var folders = Adw.PreferencesGroup.New();
        folders.SetTitle("Library Folders");
        folders.SetDescription(EnvRoots ? "This run scans the folders in REEL_DIRS; changes here are disabled." : "Reel scans these folders and their subfolders for videos.");
        var rows = new List<Gtk.Widget>();
        void Fill()
        {
            foreach (var r in rows) folders.Remove(r);
            rows.Clear();
            foreach (var root in lib.Settings.Roots.ToList())
            {
                var row = Adw.ActionRow.New();
                row.SetUseMarkup(false);
                row.SetTitle(Home(root));
                row.AddPrefix(Ui.Icon("folder-symbolic"));
                if (!EnvRoots)
                {
                    var rm = Gtk.Button.NewFromIconName("user-trash-symbolic");
                    rm.AddCssClass("flat"); rm.SetValign(Gtk.Align.Center);
                    rm.SetTooltipText("Remove Folder");
                    rm.SetSensitive(lib.Settings.Roots.Count > 1);
                    rm.OnClicked += (_, _) => { lib.SetRoots(lib.Settings.Roots.Where(x => x != root).ToList()); Fill(); };
                    row.AddSuffix(rm);
                }
                folders.Add(row);
                rows.Add(row);
            }
        }
        Fill();
        if (!EnvRoots)
        {
            var add = Gtk.Button.New();
            var c = Ui.H(6); c.Append(Ui.Icon("list-add-symbolic")); c.Append(Ui.Label("Add Folder…"));
            add.SetChild(c);
            add.AddCssClass("flat");
            add.OnClicked += async (_, _) =>
            {
                try
                {
                    var fd = Gtk.FileDialog.New();
                    fd.SetTitle("Add Folder");
                    var f = await fd.SelectFolderAsync(parent);
                    if (f?.GetPath() is { } path && !lib.Settings.Roots.Contains(path)) { lib.SetRoots([.. lib.Settings.Roots, path]); Fill(); }
                }
                catch { /* cancelled */ }
            };
            folders.SetHeaderSuffix(add);
        }
        page.Add(folders);

        // Playback
        var playback = Adw.PreferencesGroup.New();
        playback.SetTitle("Playback");
        var auto = Adw.SwitchRow.New();
        auto.SetTitle("Play Next Episode Automatically");
        auto.SetSubtitle("When an episode ends, start the next one");
        auto.SetActive(lib.Settings.AutoplayNext);
        auto.OnNotify += (_, a) =>
        {
            if (a.Pspec.GetName() != "active") return;
            lib.Settings.AutoplayNext = auto.GetActive();
            Save(lib);
        };
        playback.Add(auto);
        var player = Adw.EntryRow.New();
        player.SetTitle("Player (mpv-compatible; empty = mpv on PATH)");
        player.SetText(lib.Settings.PlayerPath ?? "");
        player.SetShowApplyButton(true);
        var using_ = Adw.ActionRow.New();
        using_.SetUseMarkup(false);
        using_.SetTitle("Using");
        void ShowUsing() => using_.SetSubtitle(lib.Player.PlayerPath ?? "mpv not found: install mpv");
        ShowUsing();
        using_.AddCssClass("property");
        player.OnApply += (_, _) =>
        {
            var t = player.GetText().Trim();
            lib.Settings.PlayerPath = t.Length == 0 ? null : t;
            Save(lib);
            ShowUsing();
        };
        playback.Add(player);
        playback.Add(using_);
        page.Add(playback);

        // Tracks
        var tracks = Adw.PreferencesGroup.New();
        tracks.SetTitle("Audio &amp; Subtitles");
        tracks.SetDescription("Choices you make on a title's page (or in mpv while it plays) are remembered for every file with the same set of tracks.");
        var remembered = Adw.ActionRow.New();
        remembered.SetTitle("Remembered Track Patterns");
        void ShowCount() => remembered.SetSubtitle(lib.RememberedPatterns == 0 ? "None yet" : Ui.Plural(lib.RememberedPatterns, "pattern"));
        ShowCount();
        var forget = Gtk.Button.NewWithLabel("Forget All");
        forget.AddCssClass("destructive-action");
        forget.SetValign(Gtk.Align.Center);
        forget.SetSensitive(lib.RememberedPatterns > 0);
        forget.OnClicked += (_, _) => { lib.ForgetTrackRules(); ShowCount(); forget.SetSensitive(false); };
        remembered.AddSuffix(forget);
        tracks.Add(remembered);
        page.Add(tracks);

        var data = Adw.PreferencesGroup.New();
        data.SetTitle("Data");
        var where = Adw.ActionRow.New();
        where.SetUseMarkup(false);
        where.SetTitle("Library cache, watched state and artwork");
        where.SetSubtitle(Home(Paths.Data));
        where.AddCssClass("property");
        data.Add(where);
        page.Add(data);

        dlg.Add(page);
        dlg.Present(parent);
    }
}
