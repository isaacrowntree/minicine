namespace Minicine.Linux;

sealed record Options(string? OpenDetails, bool PlayFirst, string? Tab, string? Search, bool NoFocus, bool PlayTrailer = false);

/// The window: header (wordmark, tabs, search, menu), the browse pages, detail pages pushed on a
/// navigation view, the Now Playing bar and toasts.
sealed class MainWindow
{
    public readonly Adw.ApplicationWindow Win;
    public readonly Library Lib;
    readonly Options opt;
    readonly Adw.NavigationView nav;
    readonly Adw.ViewStack stack;
    readonly Gtk.SearchEntry search;
    readonly Gtk.Spinner spinner;
    readonly Adw.ToastOverlay toasts;
    readonly NowPlaying np;
    readonly CastingBar cast;
    readonly Dictionary<string, BrowsePage> pages = [];
    readonly Dictionary<string, Gtk.ToggleButton> tabButtons = [];
    DetailPage? detail;
    string query = "", lastTab = "home";
    string? lastToast;
    (string Page, string Row, string Id)? lastFocus;
    bool hooksDone, firstFocusDone;
    int w = 1500, h = 940;
    uint resizeTimer;

    static readonly (string Name, string Label)[] Tabs = [("home", "Home"), ("movies", "Movies"), ("shows", "Shows"), ("videos", "Other videos")];

    public (int W, int H) Size => (w, h);
    public bool DetailOpen => detail is not null;

    /// The home banner is on screen: Home is the page shown and it isn't scrolled far down.
    public bool BannerVisible(int heroH) =>
        stack.GetVisibleChildName() == "home" && pages["home"].Scroll.GetVadjustment()!.GetValue() < heroH * 0.6;

    sealed class BrowsePage
    {
        public required string Name;
        public required Gtk.ScrolledWindow Scroll;
        public required Gtk.Box Box;
        public string Sig = "";
        public Hero? Hero;
        public List<List<Card>> Rows = [];
        public List<string> RowNames = [];
    }

    public MainWindow(Adw.Application app, Library lib, Options opt)
    {
        Lib = lib; this.opt = opt;
        Win = Adw.ApplicationWindow.New(app);
        Win.SetTitle("Minicine");
        Win.SetDefaultSize(w, h);
        Win.SetSizeRequest(720, 520);
        Win.AddCssClass("minicine");

        // Header
        var header = Adw.HeaderBar.New();
        header.AddCssClass("minicine-header");
        var mark = Ui.Label("MINICINE", "wordmark");
        header.PackStart(mark);
        stack = Adw.ViewStack.New();
        stack.SetVhomogeneous(false);
        foreach (var (name, label) in Tabs) AddPage(name, label);
        AddPage("search", "Search").SetVisible(false);
        // Text tabs (the Mac's look); a radio group of toggle buttons driving the stack.
        var tabs = Ui.H(4, "tabs");
        Gtk.ToggleButton? group = null;
        foreach (var (name, label) in Tabs)
        {
            var b = Gtk.ToggleButton.NewWithLabel(label);
            b.SetFocusOnClick(false);
            if (group is null) { group = b; b.SetActive(true); } else b.SetGroup(group);
            b.OnToggled += (_, _) => { if (b.GetActive()) stack.SetVisibleChildName(name); };
            tabButtons[name] = b;
            tabs.Append(b);
        }
        header.PackStart(tabs);
        header.SetTitleWidget(Ui.H());

        var menu = Gio.Menu.New();
        var s1 = Gio.Menu.New();
        s1.Append("Rescan Folders", "app.rescan");
        menu.AppendSection(null, s1);
        var s2 = Gio.Menu.New();
        s2.Append("Preferences", "app.preferences");
        s2.Append("Keyboard Shortcuts", "app.shortcuts");
        s2.Append("About Minicine", "app.about");
        menu.AppendSection(null, s2);
        var menuButton = Gtk.MenuButton.New();
        menuButton.SetIconName("open-menu-symbolic");
        menuButton.SetMenuModel(menu);
        menuButton.SetTooltipText("Main Menu");
        menuButton.SetPrimary(true);
        header.PackEnd(menuButton);

        search = Gtk.SearchEntry.New();
        search.SetPlaceholderText("Search  /");
        search.AddCssClass("minicine-search");
        search.SetSizeRequest(240, -1);
        search.SetValign(Gtk.Align.Center);
        search.OnSearchChanged += (_, _) => SetQuery(search.GetText());
        search.OnActivate += (_, _) => FocusFirstCard();
        // Escape / Down are handled before the entry's own bindings (its "stop-search" signal path logs a
        // GValue critical through the bindings).
        var sk = Gtk.EventControllerKey.New();
        sk.SetPropagationPhase(Gtk.PropagationPhase.Capture);
        sk.OnKeyPressed += (_, a) =>
        {
            if (a.Keyval == Keys.Escape) { search.SetText(""); if (!FocusFirstCard()) Win.SetFocus(null); return true; }
            return a.Keyval == Keys.Down && FocusFirstCard();
        };
        search.AddController(sk);
        header.PackEnd(search);
        spinner = Gtk.Spinner.New();
        spinner.SetTooltipText("Scanning folders…");
        header.PackEnd(spinner);

        var browse = Adw.ToolbarView.New();
        browse.AddTopBar(header);
        browse.SetExtendContentToTopEdge(true);
        browse.SetTopBarStyle(Adw.ToolbarStyle.Flat);
        browse.SetContent(stack);

        nav = Adw.NavigationView.New();
        var root = Adw.NavigationPage.New(browse, "Minicine");
        root.SetTag("browse");
        nav.Add(root);
        nav.OnPopped += (_, a) =>
        {
            if (detail is not null && a.Page == detail.Page) detail = null;
            RestoreFocus();
        };

        toasts = Adw.ToastOverlay.New();
        toasts.SetChild(nav);
        toasts.SetVexpand(true);

        np = new NowPlaying(this);
        cast = new CastingBar(this);
        var layout = Ui.V();
        layout.Append(toasts);
        layout.Append(np.Root);
        layout.Append(cast.Root);
        Win.SetContent(layout);

        stack.OnNotify += (_, a) =>
        {
            if (a.Pspec.GetName() != "visible-child-name") return;
            var name = stack.GetVisibleChildName() ?? "home";
            if (name != "search")
            {
                lastTab = name;
                foreach (var (n, b) in tabButtons) b.SetActive(n == name);
                if (query.Length > 0) search.SetText("");   // picking a tab ends the search
                Render(pages[name]);
                pages[name].Scroll.GetVadjustment()!.SetValue(0);
            }
        };

        Win.OnNotify += (_, a) =>
        {
            var n = a.Pspec.GetName();
            if (n is not ("default-width" or "default-height" or "maximized" or "fullscreened")) return;
            if (resizeTimer != 0) GLib.Functions.SourceRemove(resizeTimer);
            resizeTimer = GLib.Functions.TimeoutAdd(0, 120, () => { resizeTimer = 0; Relayout(); return false; });
        };

        var keys = Gtk.EventControllerKey.New();
        keys.OnKeyPressed += (_, a) => WindowKey(a.Keyval, a.State);
        Win.AddController(keys);

        AddActions();
        lib.Changed += Refresh;
        lib.PlayerClosed += () => Win.Present();
        lib.Command += OnCommand;
        if (opt.Tab is { } tab && pages.ContainsKey(tab)) stack.SetVisibleChildName(tab);
        if (opt.Search is { Length: > 0 } q) search.SetText(q);
        Refresh();
    }

    Adw.ViewStackPage AddPage(string name, string label)
    {
        var box = Ui.V();
        var scroll = Gtk.ScrolledWindow.New();
        scroll.SetPolicy(Gtk.PolicyType.Never, Gtk.PolicyType.Automatic);
        scroll.SetChild(box);
        scroll.SetVexpand(true);
        scroll.AddCssClass("browse");
        pages[name] = new BrowsePage { Name = name, Scroll = scroll, Box = box };
        return stack.AddTitled(scroll, name, label);
    }

    BrowsePage Visible => pages[stack.GetVisibleChildName() ?? "home"];

    void Relayout()
    {
        var nw = Win.GetWidth() > 0 ? Win.GetWidth() : w;
        var nh = Win.GetHeight() > 0 ? Win.GetHeight() : h;
        if (nw == w && nh == h) return;
        w = nw; h = nh;
        Render(Visible);
        detail?.Refresh();
    }

    // ---------- keyboard ----------

    bool WindowKey(uint key, Gdk.ModifierType state)
    {
        var mods = state & (Gdk.ModifierType.ControlMask | Gdk.ModifierType.AltMask | Gdk.ModifierType.SuperMask);
        if (mods != 0) return false;
        if ((key == Keys.Slash || key == Keys.KpDivide) && detail is null) { search.GrabFocus(); return true; }
        if (key == Keys.Escape)
        {
            if (detail is not null) { nav.Pop(); return true; }
            if (query.Length > 0) { search.SetText(""); FocusFirstCard(); return true; }
        }
        return false;
    }

    public void FocusSearch() { if (detail is not null) nav.Pop(); search.GrabFocus(); }

    public bool FocusFirstCard()
    {
        var p = Visible;
        if (p.Rows.Count == 0 || p.Rows[0].Count == 0) return false;
        p.Rows[0][0].Root.GrabFocus();
        if (p.Hero is not null) ScrollTop(p);
        return true;
    }

    static void ScrollTop(BrowsePage p) => GLib.Functions.IdleAdd(0, () => { p.Scroll.GetVadjustment()!.SetValue(0); return false; });

    /// Arrow keys between cards, the same in strips and grids: left/right within a row, up/down to the row above/below.
    public bool Move(Card c, int dr, int dc)
    {
        var p = Visible;
        var rows = p.Rows;
        if (c.Row >= rows.Count) return false;
        var r = c.Row; var col = c.Col;
        if (dc != 0) col = Math.Clamp(col + dc, 0, rows[r].Count - 1);
        else if (dr < 0)
        {
            if (r == 0)
            {
                if (p.Hero is { } hero) { hero.PlayButton.GrabFocus(); ScrollTop(p); }
                else search.GrabFocus();
                return true;
            }
            r--;
        }
        else r = Math.Min(rows.Count - 1, r + 1);
        col = Math.Min(col, rows[r].Count - 1);
        rows[r][col].Root.GrabFocus();
        if (r == 0 && p.Hero is not null) ScrollTop(p);
        return true;
    }

    public void Focused(Card c)
    {
        var p = Visible;
        if (c.Row < p.RowNames.Count) lastFocus = (p.Name, p.RowNames[c.Row], c.Id);
    }

    void RestoreFocus()
    {
        var p = Visible;
        if (lastFocus is { } f && f.Page == p.Name)
            for (var r = 0; r < p.Rows.Count; r++)
                if (p.RowNames[r] == f.Row && p.Rows[r].FirstOrDefault(c => c.Id == f.Id) is { } card) { card.Root.GrabFocus(); return; }
        FocusFirstCard();
    }

    /// From a minicine:// link (or another app): open a title's page, or search.
    void OnCommand(string kind, string arg)
    {
        Win.Present();
        if (kind == "open" && Lib.Titles.FirstOrDefault(t => t.Id == arg) is { } t) OpenDetail(t);
        else if (kind == "search")
        {
            if (detail is not null) nav.Pop();
            search.SetText(arg);
            search.GrabFocus();
            search.SetPosition(-1);
        }
    }

    // ---------- search ----------

    void SetQuery(string q)
    {
        query = q.Trim();
        if (query.Length > 0)
        {
            if (stack.GetVisibleChildName() != "search")
            {
                foreach (var b in tabButtons.Values) b.SetActive(false);
                lastTab = stack.GetVisibleChildName() ?? "home";
                stack.SetVisibleChildName("search");
            }
            Render(pages["search"]);
            pages["search"].Scroll.GetVadjustment()!.SetValue(0);
        }
        else if (stack.GetVisibleChildName() == "search") stack.SetVisibleChildName(lastTab);
    }

    // ---------- library changes ----------

    void Refresh()
    {
        spinner.SetVisible(Lib.Scanning);
        spinner.SetSpinning(Lib.Scanning);
        if (Lib.Toast != lastToast)
        {
            lastToast = Lib.Toast;
            if (lastToast is { } t)
            {
                var toast = Adw.Toast.New(t);
                toast.SetTimeout(3);
                toasts.AddToast(toast);
            }
        }
        np.Refresh();
        cast.Refresh();
        Render(Visible);
        detail?.Refresh();
        if (Lib.Loaded && !firstFocusDone && !opt.NoFocus && detail is null && Visible.Rows.Count > 0)
        {
            firstFocusDone = true;
            if (Win.GetFocus() is not Gtk.Text) FocusFirstCard();
        }
        RunHooks();
    }

    /// Test hooks: --open-details <search>, --play-first.
    void RunHooks()
    {
        if (hooksDone || !Lib.Loaded || Lib.Titles.Count == 0) return;
        hooksDone = true;
        if (opt.OpenDetails is { } q && Lib.Search(q).FirstOrDefault() is { } t)
        {
            OpenDetail(t);
            if (opt.PlayTrailer) detail?.PlayTrailer();
        }
        if (opt.PlayFirst && (Lib.Titles.FirstOrDefault(x => x.Type == TitleType.Show)?.Episodes.FirstOrDefault() ?? Lib.Titles[0].Item) is { } item)
            Lib.Play(item);
    }

    (string Name, IReadOnlyList<Title> Titles, bool Strip)[] Sections(string page, out Title? hero)
    {
        hero = null;
        var all = Lib.Titles;
        switch (page)
        {
            case "search":
                return [($"Results for “{query}”", query.Length == 0 ? [] : Lib.Search(query), false)];
            case "home":
                hero = Lib.Hero();
                return Lib.HomeRows().Select(r => (r.Name, r.Titles, true)).ToArray();
            default:
                // Genre strips, then everything as a grid.
                var type = page == "movies" ? TitleType.Movie : page == "shows" ? TitleType.Show : TitleType.Video;
                return Lib.TabRows(type).Select(r => (r.Name, r.Titles, !r.Grid)).ToArray();
        }
    }

    void Render(BrowsePage p)
    {
        var sections = Sections(p.Name, out var hero);
        var pad = (int)Math.Max(28, w * 0.04);
        const int gap = 12;
        var cardW = (int)Math.Min(340, Math.Max(220, w * 0.19));
        var cols = Math.Max(1, (w - 2 * pad + gap) / (cardW + gap));
        var gridW = (w - 2 * pad - (cols - 1) * gap) / cols;
        var heroH = (int)Math.Min(h * 0.72, w * 0.52);

        var sig = $"{w}x{h}|{hero?.Id}|{Lib.Loaded}|{Lib.Roots.Count}|{(Lib.Titles.Count == 0 ? string.Join(",", Lib.Roots) : "")}|" + string.Join(";", sections.Select(s => s.Name + ":" + string.Join(",", s.Titles.Select(t => t.Id))));
        var byId = Lib.Titles.ToDictionary(t => t.Id);
        if (sig == p.Sig)
        {
            if (p.Hero is { } hh && hero is not null) hh.Update(hero);
            foreach (var row in p.Rows) foreach (var c in row) if (byId.TryGetValue(c.Id, out var t)) c.Update(t);
            return;
        }

        var hadFocus = p.Rows.SelectMany(r => r).FirstOrDefault(c => c.Root.HasFocus);
        p.Sig = sig;
        Ui.Clear(p.Box);
        p.Rows = []; p.RowNames = []; p.Hero = null;

        var rowsBox = Ui.V();
        rowsBox.SetMarginBottom(60);
        foreach (var (name, titles, strip) in sections)
        {
            if (titles.Count == 0) continue;
            var section = Ui.V(8);
            section.SetMarginBottom(strip ? 22 : 4);
            var header = Ui.Label(name, "row-title");
            header.SetMarginStart(pad);
            if (!strip) header.SetMarginTop(8);
            section.Append(header);
            if (strip)
            {
                var r = p.Rows.Count;
                var line = Ui.H(gap);
                line.SetMarginStart(pad); line.SetMarginEnd(pad); line.SetMarginTop(12); line.SetMarginBottom(12);
                line.SetHalign(Gtk.Align.Start);   // a short row keeps its cards together (a card's labels expand)
                var cards = titles.Select((t, c) => new Card(this, t, cardW, r, c)).ToList();
                foreach (var c in cards) line.Append(c.Root);
                var sc = Gtk.ScrolledWindow.New();
                sc.SetPolicy(Gtk.PolicyType.External, Gtk.PolicyType.Never);
                sc.SetPropagateNaturalHeight(true);
                sc.SetChild(line);
                sc.AddCssClass("strip");
                section.Append(sc);
                p.Rows.Add(cards); p.RowNames.Add(name);
            }
            else
            {
                for (var start = 0; start < titles.Count; start += cols)
                {
                    var r = p.Rows.Count;
                    var line = Ui.H(gap);
                    line.SetMarginStart(pad); line.SetMarginEnd(pad); line.SetMarginTop(10); line.SetMarginBottom(10);
                    line.SetHalign(Gtk.Align.Start);
                    var cards = titles.Skip(start).Take(cols).Select((t, c) => new Card(this, t, gridW, r, c)).ToList();
                    foreach (var c in cards) line.Append(c.Root);
                    section.Append(line);
                    p.Rows.Add(cards); p.RowNames.Add(name);
                }
            }
            rowsBox.Append(section);
        }

        if (p.Rows.Count == 0 && !Lib.Loaded)
            // The page's own shape, pulsing, until the first scan is done (no spinner).
            p.Box.Append(Skeleton.Build(w, p.Name == "home" ? heroH : 0, pad, cardW, gap));
        else if (p.Rows.Count == 0)
            p.Box.Append(EmptyState(p.Name));
        else if (hero is not null)
        {
            // The first row overlaps the bottom of the banner, as on the Mac.
            p.Hero = new Hero(this, hero, heroH, pad);
            var main = Ui.V();
            main.SetValign(Gtk.Align.Start);
            main.Append(p.Hero.Root);
            var ov = Gtk.Overlay.New();
            ov.SetChild(main);
            rowsBox.SetMarginTop(heroH - 60);
            rowsBox.SetValign(Gtk.Align.Start);
            ov.AddOverlay(rowsBox);
            ov.SetMeasureOverlay(rowsBox, true);
            p.Box.Append(ov);
        }
        else
        {
            rowsBox.SetMarginTop(64);   // clear the floating header bar
            p.Box.Append(rowsBox);
        }

        if (hadFocus is not null)
        {
            var target = p.Rows.SelectMany(r => r).FirstOrDefault(c => c.Id == hadFocus.Id && c.Row == hadFocus.Row)
                         ?? p.Rows.SelectMany(r => r).FirstOrDefault(c => c.Id == hadFocus.Id);
            if (target is not null) target.Root.GrabFocus(); else FocusFirstCard();
        }
    }

    // ---------- empty states ----------

    Gtk.Widget EmptyState(string page)
    {
        var top = (int)Math.Max(40, h * 0.2) + 40;
        if (page == "search")
        {
            var m = Ui.EmptyMessage("system-search-symbolic", $"No results for “{query}”",
                "Check the spelling, or try a show, a film or an actor’s name.",
                Ui.Pill("Clear Search", "edit-clear-symbolic", false, () => search.SetText("")));
            m.SetMarginTop(top);
            return m;
        }
        if (Lib.Titles.Count > 0)
        {
            // This tab is empty, the library isn't.
            var (what, icon) = page switch { "movies" => ("films", "video-x-generic-symbolic"), "shows" => ("shows", "video-display-symbolic"), _ => ("other videos", "folder-videos-symbolic") };
            var m = Ui.EmptyMessage(icon, $"No {what} yet", $"Your {what} show up here as soon as they’re in your folders.");
            m.SetMarginTop(top);
            return m;
        }
        Gtk.Box msg;
        if (Lib.Roots.Count == 0)
            msg = Ui.EmptyMessage("folder-videos-symbolic", "Bring your films and shows",
                "Choose the folders where your videos are. Minicine finds the films, shows and episodes, and adds posters and details.",
                Ui.Pill("Choose Folders…", "folder-new-symbolic", true, AddFolder));
        else
        {
            var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            var folders = Lib.Roots.Select(r => r.Replace(home, "~")).ToList();
            var list = folders.Count <= 1 ? folders.FirstOrDefault() ?? "" : string.Join(", ", folders[..^1]) + " and " + folders[^1];
            msg = Ui.EmptyMessage("folder-videos-symbolic", "No videos yet",
                $"Nothing to play in {list} so far. Videos show up here as soon as they’re added.",
                Ui.Pill("Add Folders…", "folder-new-symbolic", true, AddFolder),
                Ui.Pill("Change Folders…", "emblem-system-symbolic", false, () => Preferences.Show(Win, Lib)));
        }
        msg.SetMarginTop(top);
        return new BackdropView(msg).Root;
    }

    async void AddFolder()
    {
        try
        {
            var fd = Gtk.FileDialog.New();
            fd.SetTitle("Add Folders");
            var f = await fd.SelectFolderAsync(Win);
            if (f?.GetPath() is { } path && !Lib.Settings.Roots.Contains(path)) Lib.SetRoots([.. Lib.Settings.Roots, path]);
        }
        catch { /* cancelled */ }
    }

    // ---------- detail ----------

    public void OpenDetail(Title t)
    {
        if (detail is not null)
        {
            if (detail.TitleId == t.Id) return;
            nav.Pop();
        }
        detail = new DetailPage(this, t);
        nav.Push(detail.Page);
        var d = detail;
        GLib.Functions.IdleAdd(0, () => { d.FocusDefault(); return false; });
    }

    public void CloseDetail(DetailPage d)
    {
        if (detail == d) nav.Pop();
    }

    // ---------- actions ----------

    void AddActions()
    {
        void Act(string name, Action<string> run)
        {
            var a = Gio.SimpleAction.New(name, GLib.VariantType.New("s"));
            a.OnActivate += (_, args) => { if (args.Parameter is { } v) run(v.GetString(out nuint _len)); };
            Win.AddAction(a);
        }
        Title? T(string id) => Lib.Titles.FirstOrDefault(t => t.Id == id);
        Item? I(string id) => Lib.Items.FirstOrDefault(i => i.Id == id);
        Act("play", id => { if (T(id) is { } t) Lib.Play(t.Item); });
        Act("play-start", id => { if (T(id) is { } t) Lib.Play(t.Item, true); });
        Act("info", id => { if (T(id) is { } t) OpenDetail(t); });
        Act("toggle-watched", id =>
        {
            if (T(id) is not { } t) return;
            if (t.Type == TitleType.Show) Lib.SetWatched(t.Episodes, !t.AllWatched);
            else Lib.SetWatched([t.Item], !t.Item.Watched);
        });
        Act("reveal", id => { if (T(id) is { } t) Lib.Reveal(t.Item); });
        Act("trash", id => { if (T(id) is { } t) ConfirmTrash(t); });
        Act("ep-play", id => { if (I(id) is { } i) Lib.Play(i); });
        Act("ep-play-start", id => { if (I(id) is { } i) Lib.Play(i, true); });
        Act("ep-watched", id => { if (I(id) is { } i) Lib.SetWatched([i], !i.Watched); });
        Act("ep-reveal", id => { if (I(id) is { } i) Lib.Reveal(i); });
        Act("cast", arg =>
        {
            var parts = arg.Split('\u001f');
            if (parts.Length != 2 || I(parts[0]) is not { } i || Lib.Casting.Devices.FirstOrDefault(d => d.Id == parts[1]) is not { } tv) return;
            if (Casting.Go2tv is null) { NeedGo2tv(); return; }
            Lib.Casting.Cast(i, tv);
        });
        void Plain(string name, Action run)
        {
            var a = Gio.SimpleAction.New(name, null);
            a.OnActivate += (_, _) => run();
            Win.AddAction(a);
        }
        Plain("cast-stop", () => Lib.Casting.Stop());
        Plain("cast-search", () => Lib.Casting.Search(force: true));

        var find = Gio.SimpleAction.New("search", null);
        find.OnActivate += (_, _) => FocusSearch();
        Win.AddAction(find);
    }

    void NeedGo2tv()
    {
        var dlg = Adw.AlertDialog.New("Play on TV needs go2tv",
            "go2tv is a free app that sends videos to TVs over DLNA. Download the Linux release from " +
            "https://github.com/alexballas/go2tv/releases/latest, unzip it and put the go2tv program in ~/.local/bin " +
            "(or anywhere on your PATH, then restart Minicine). Then try again.");
        dlg.AddResponse("ok", "OK");
        dlg.SetDefaultResponse("ok");
        dlg.SetCloseResponse("ok");
        dlg.Present(Win);
    }

    void ConfirmTrash(Title t)
    {
        var list = t.Type == TitleType.Show ? (IReadOnlyList<Item>)t.Episodes.ToList() : [t.Item];
        var dlg = Adw.AlertDialog.New($"Move “{t.DisplayTitle}” to the Trash?", Lib.TrashDescription(list));
        dlg.AddResponse("cancel", "Cancel");
        dlg.AddResponse("trash", "Move to Trash");
        dlg.SetResponseAppearance("trash", Adw.ResponseAppearance.Destructive);
        dlg.SetDefaultResponse("cancel");
        dlg.SetCloseResponse("cancel");
        dlg.OnResponse += async (_, a) =>
        {
            if (a.Response != "trash") return;
            if (detail?.TitleId == t.Id) nav.Pop();
            try { await Lib.TrashAsync(list); } catch { }
        };
        dlg.Present(Win);
    }
}
