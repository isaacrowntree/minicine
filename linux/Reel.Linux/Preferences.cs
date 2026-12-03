namespace Reel.Linux;

/// Preferences: library folders, TVs for Play on TV, autoplay, player path, remembered track choices.
static class Preferences
{
    static bool EnvRoots => Environment.GetEnvironmentVariable("REEL_DIRS") is { Length: > 0 };

    public static void Save(Library lib) => lib.SaveSettings();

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
        var unhook = AddTvs(page, lib);
        dlg.OnClosed += (_, _) => unhook();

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

    /// TVs (Play on TV): the ones found with their address, the addresses added by hand (removable), and a field to add
    /// one. Two groups, so the list can be rebuilt without touching the entry being typed in. Returns the unsubscribe.
    static Action AddTvs(Adw.PreferencesPage page, Library lib)
    {
        var c = lib.Casting;
        var list = Adw.PreferencesGroup.New();
        list.SetTitle("TVs");
        var again = Gtk.Button.New();
        var ac = Ui.H(6); ac.Append(Ui.Icon("view-refresh-symbolic")); ac.Append(Ui.Label("Look Again"));
        again.SetChild(ac);
        again.AddCssClass("flat");
        again.OnClicked += (_, _) => c.Search(force: true);
        list.SetHeaderSuffix(again);
        var rows = new List<Gtk.Widget>();
        var shown = "";
        void Fill()
        {
            list.SetDescription(Casting.Go2tv is null
                ? "Play on TV uses go2tv, a free app: download the Linux release from https://github.com/alexballas/go2tv/releases/latest and put go2tv in ~/.local/bin."
                : "Play on TV sends videos with go2tv over DLNA. If a TV isn’t found (some VPNs block it), add its address.");
            var sig = $"{c.Searching}|{string.Join(";", c.Devices.Select(d => d.Name + "@" + d.Location))}|{string.Join(";", c.Addresses)}";
            if (sig == shown) return;
            shown = sig;
            foreach (var r in rows) list.Remove(r);
            rows.Clear();
            void Add(Gtk.Widget w) { list.Add(w); rows.Add(w); }
            if (c.Devices.Count == 0)
            {
                var none = Adw.ActionRow.New();
                none.SetTitle(c.Searching ? "Looking for TVs…" : "No TVs found yet.");
                none.AddCssClass("dim-label");
                Add(none);
            }
            foreach (var tv in c.Devices)
            {
                var row = Adw.ActionRow.New();
                row.SetUseMarkup(false);
                row.SetTitle(tv.Name);
                row.AddPrefix(Ui.Icon("video-display-symbolic"));
                var host = Ui.Label(Uri.TryCreate(tv.Location, UriKind.Absolute, out var u) ? u.Host : "", "dim-label");
                host.SetValign(Gtk.Align.Center);
                row.AddSuffix(host);
                Add(row);
            }
            foreach (var a in c.Addresses)
            {
                var row = Adw.ActionRow.New();
                row.SetUseMarkup(false);
                row.SetTitle(a);
                row.AddCssClass("dim-label");
                row.AddPrefix(Ui.Icon("network-wired-symbolic"));
                var rm = Gtk.Button.NewFromIconName("list-remove-symbolic");
                rm.AddCssClass("flat"); rm.SetValign(Gtk.Align.Center);
                rm.SetTooltipText("Forget this address");
                rm.OnClicked += (_, _) => c.RemoveAddress(a);
                row.AddSuffix(rm);
                Add(row);
            }
        }
        Fill();
        page.Add(list);

        var addGroup = Adw.PreferencesGroup.New();
        var entry = Adw.EntryRow.New();
        entry.SetTitle("TV address, e.g. 192.168.1.20");
        var add = Gtk.Button.NewWithLabel("Add");
        add.AddCssClass("flat"); add.SetValign(Gtk.Align.Center);
        add.SetSensitive(false);
        void AddEntry()
        {
            var a = entry.GetText().Trim();
            if (a.Length == 0 || c.Addresses.Contains(a)) return;
            c.AddAddress(a);
            entry.SetText("");
        }
        add.OnClicked += (_, _) => AddEntry();
        entry.OnEntryActivated += (_, _) => AddEntry();
        entry.OnChanged += (_, _) => add.SetSensitive(entry.GetText().Trim().Length > 0);
        entry.AddSuffix(add);
        addGroup.Add(entry);
        page.Add(addGroup);

        lib.Changed += Fill;
        c.Search();
        return () => lib.Changed -= Fill;
    }
}
