using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Minicine;

namespace MinicineWin;

/// The shell: top bar, Home (hero + rows) or a grid, the details overlay, Now Playing, toast, and keyboard navigation.
/// Views are rebuilt only when the set of rows/titles changes; otherwise each card is refreshed in place,
/// so the once-a-second player updates never cost focus, scroll position or images.
public partial class MainWindow : Window
{
    public Library Lib { get; }

    enum Tab { Home, Movies, Shows, Other }
    static readonly (Tab Tab, string Name)[] TabNames = [(Tab.Home, "Home"), (Tab.Movies, "Movies"), (Tab.Shows, "Shows"), (Tab.Other, "Other videos")];
    const double Gap = 12;

    Tab tab = Tab.Home;
    string query = "";
    readonly Dictionary<Tab, Button> tabButtons = [];

    // Built rows. nav[r][c] is the card at row r, column c (strips and grid rows alike).
    readonly Dictionary<string, CardView> cards = [];
    readonly Dictionary<string, StripRow> strips = [];
    readonly List<List<CardView>> nav = [];
    readonly List<Panel> gridPanels = [];
    string? layoutKey;
    HeroView? hero;
    DetailView? detail;
    readonly NowPlayingBar nowPlaying;
    readonly CastingBar casting;
    string? lastFocusKey;
    string? shownToast;
    Action? closeConfirm;
    string? skeletonKey, emptyKey;
    double pad = 28, cardW = 260, gridW = 260;
    int cols = 4;

    sealed record Section(string Name, IReadOnlyList<Title> Titles, bool Strip);

    public MainWindow()
    {
        InitializeComponent();
        Lib = new Library();      // on the UI thread: Library.Changed is raised here
        nowPlaying = new NowPlayingBar(Lib);
        NowPlayingHost.Content = nowPlaying;
        casting = new CastingBar(Lib);
        CastingHost.Content = casting;

        try { Icon = BitmapFrame.Create(new Uri("pack://application:,,,/Assets/Minicine.ico", UriKind.Absolute)); } catch (Exception e) { App.Log(e); }
        var wa = SystemParameters.WorkArea;
        Width = Math.Min(1500, wa.Width - 40);
        Height = Math.Min(940, wa.Height - 40);
        MinWidth = Math.Min(MinWidth, wa.Width);
        MinHeight = Math.Min(MinHeight, wa.Height);

        foreach (var (t, name) in TabNames)
        {
            var b = Ui.Button(name, "TabButton", () => SelectTab(t));
            b.Margin = new Thickness(0, 0, 20, 0);
            tabButtons[t] = b;
            Tabs.Children.Add(b);
        }
        SettingsButton.Click += (_, _) => OpenSettings();
        Search.TextChanged += (_, _) => OnSearchChanged();
        ClearSearch.Click += (_, _) => { Search.Text = ""; Search.Focus(); };
        Search.GotKeyboardFocus += (_, _) => UpdateSearchHints();
        Search.LostKeyboardFocus += (_, _) => UpdateSearchHints();
        Page.AddHandler(RequestBringIntoViewEvent, new RequestBringIntoViewEventHandler(OnPageBringIntoView));

        Lib.Changed += Refresh;
        Lib.Command += OnCommand;
        Lib.PlayerClosed += () => Chrome.BringToFront(this);
        Closing += (_, _) => Lib.Casting.StopForQuit();      // stop the TV before go2tv is cut off mid-stream
        SourceInitialized += (_, _) =>
        {
            Chrome.Apply(this);
            HwndSource.FromHwnd(new WindowInteropHelper(this).Handle)?.AddHook(WndProc);
        };
        Loaded += async (_, _) =>
        {
            Images.SetDpi(VisualTreeHelper.GetDpi(this).DpiScaleX);
            Relayout();
            Lib.Casting.Search();      // so Play on TV already lists the TVs when it is first opened
            try { await Lib.StartAsync(); }
            catch (Exception e) { App.Log(e); ShowError("Couldn’t scan your folders. Details are in error.log."); }
            if (FocusManager.GetFocusedElement(this) is null) FocusFirstCard();
            libraryStarted = true;
            foreach (var link in pendingLinks) await HandleLink(link);
            pendingLinks.Clear();
        };
        DpiChanged += (_, e) => Images.SetDpi(e.NewDpi.DpiScaleX);
        Activated += (_, _) => { Lib.RefreshResume(); UpdateTrailer(); };      // pick up resume points the player wrote meanwhile
        Deactivated += (_, _) => UpdateTrailer();
        StateChanged += (_, _) => UpdateTrailer();
        Scroller.ScrollChanged += (_, _) => UpdateTrailer();
        Scroller.SizeChanged += (_, _) => Relayout();
        PreviewKeyDown += OnPreviewKeyDown;
        PreviewTextInput += OnPreviewTextInput;
        UpdateSearchHints();
    }

    public void ShowError(string message)
    {
        try { Lib?.ShowToast(message); } catch { }
    }

    // ---------- layout ----------

    void Relayout()
    {
        var w = Scroller.ActualWidth;
        if (w <= 0) return;
        pad = Math.Round(Math.Max(28, w * 0.04));
        cardW = Math.Round(Math.Min(340, Math.Max(220, w * 0.19)));
        cols = Math.Max(1, (int)((w - 2 * pad + Gap) / (cardW + Gap)));
        gridW = Math.Floor((w - 2 * pad - (cols - 1) * Gap) / cols);
        TopBarContent.Margin = new Thickness(pad, 14, pad, 26);
        Refresh();
    }

    (Title? Hero, List<Section> Sections) BuildSections()
    {
        if (query.Length > 0) return (null, [new Section($"Results for “{query}”", Lib.Search(query), false)]);
        if (tab != Tab.Home)
        {
            var type = tab switch { Tab.Movies => TitleType.Movie, Tab.Shows => TitleType.Show, _ => TitleType.Video };
            // Genre strips first, then everything as a grid.
            return (null, Lib.TabRows(type).Select(r => new Section(r.Name, r.Titles, !r.Grid)).ToList());
        }
        return (Lib.Hero(), Lib.HomeRows().Select(r => new Section(r.Name, r.Titles, true)).ToList());
    }

    /// Everything visible, from the library's current state. Called on Library.Changed, resize, tab and search changes.
    void Refresh()
    {
        if (Scroller.ActualWidth <= 0) return;
        var (heroTitle, sections) = BuildSections();
        sections = sections.Where(s => s.Titles.Count > 0).ToList();

        // Hero, or while the first scan runs, a skeleton of the home page.
        var viewH = Scroller.ActualHeight > 0 ? Scroller.ActualHeight : 900;
        var heroH = Math.Round(Math.Min(viewH * 0.72, Scroller.ActualWidth * 0.52));
        var loading = !Lib.Loaded && query.Length == 0 && sections.Count == 0;
        if (loading)
        {
            hero?.StopTrailer();
            hero = null;
            var sk = $"{Scroller.ActualWidth}|{heroH}|{pad}|{cardW}";
            if (sk != skeletonKey || HeroHost.Content is HeroView or null)
            {
                skeletonKey = sk;
                HeroHost.Content = Placeholders.SkeletonHome(Scroller.ActualWidth, heroH, pad, cardW, Gap);
            }
        }
        else
        {
            skeletonKey = null;
            if (heroTitle is null) { hero?.StopTrailer(); hero = null; HeroHost.Content = null; }
            else if (hero is not null && hero.Title.Id == heroTitle.Id) hero.Update(heroTitle);
            else { hero?.StopTrailer(); hero = new HeroView(this, heroTitle); HeroHost.Content = hero; }
        }
        hero?.Layout(heroH, pad);
        RowsPanel.Margin = new Thickness(0, loading ? 0 : hero is null ? 84 : -60, 0, 0);

        // Rows: one strip per Home section; grid sections are cut into rows of `cols` cards.
        var rows = new List<(string? Header, string Section, List<Title> Titles, bool Strip)>();
        foreach (var s in sections)
        {
            if (s.Strip) rows.Add((s.Name, s.Name, s.Titles.ToList(), true));
            else
                for (var i = 0; i < s.Titles.Count; i += cols)
                    rows.Add((i == 0 ? s.Name : null, s.Name, s.Titles.Skip(i).Take(cols).ToList(), false));
        }
        var key = $"{cardW}|{gridW}|{pad}|{hero?.Title.Id}|" + string.Join(";", rows.Select(r => $"{r.Header}/{r.Section}:{string.Join(",", r.Titles.Select(t => t.Id))}"));
        if (key != layoutKey) { layoutKey = key; BuildRows(rows); }
        else
            for (var r = 0; r < rows.Count && r < nav.Count; r++)
                for (var c = 0; c < rows[r].Titles.Count && c < nav[r].Count; c++)
                    nav[r][c].Update(rows[r].Titles[c]);

        // Empty states (with a film's backdrop behind them when there are no videos at all).
        if (sections.Count == 0 && !loading) ShowEmpty(viewH);
        else { emptyKey = null; EmptyHost.Content = null; }
        var bare = Lib.Loaded && Lib.Titles.Count == 0 && query.Length == 0;
        if (bare && BackdropHost.Content is null) BackdropHost.Content = new BackdropView();
        else if (!bare) BackdropHost.Content = null;

        ScanningText.Visibility = Lib.Scanning ? Visibility.Visible : Visibility.Collapsed;
        foreach (var (t, b) in tabButtons) b.Tag = t == tab && query.Length == 0 ? "on" : null;

        // Toast
        if (Lib.Toast != shownToast)
        {
            shownToast = Lib.Toast;
            if (shownToast is not null) { ToastText.Text = shownToast; Ui.Fade(ToastBox, 1, 200); }
            else Ui.Fade(ToastBox, 0, 300);
        }

        // Details
        if (detail is not null)
        {
            if (Lib.Titles.FirstOrDefault(t => t.Id == detail.TitleId) is { } dt) detail.Refresh(dt);
            else if (Lib.Loaded && !Lib.Scanning) CloseDetails();      // it was moved to the Recycle Bin or disappeared
        }

        // Now Playing (hidden behind the details panel, like the Mac app)
        var playing = Lib.Player.IsActive && detail is null;
        NowPlayingHost.Visibility = playing ? Visibility.Visible : Visibility.Collapsed;
        if (Lib.Player.IsActive) nowPlaying.Refresh();

        // Play on TV
        CastingHost.Visibility = casting.Refresh() ? Visibility.Visible : Visibility.Collapsed;
        UpdateTrailer();
    }

    /// The banner trailer plays only when nothing else needs the screen: trailers on, details closed, player idle,
    /// Minicine active and not minimised, and the banner mostly on screen.
    void UpdateTrailer()
    {
        if (hero is null) return;
        hero.SetTrailerAllowed(Lib.Settings.BannerTrailers && detail is null && !Lib.Player.IsActive && IsActive
            && WindowState != WindowState.Minimized && ConfirmHost.Content is null && Scroller.VerticalOffset < hero.Height * 0.6);
    }

    void ShowEmpty(double viewH)
    {
        var folders = string.Join(", ", Lib.Roots);
        string kind = Lib.Loaded && Lib.Titles.Count == 0 && Tools.Find("ffprobe") is null ? "ffprobe"
            : query.Length > 0 ? "query:" + query
            : Lib.Roots.Count == 0 ? "roots"
            : Lib.Titles.Count == 0 ? "none:" + folders
            : "tab:" + tab;
        EmptyHost.Margin = new Thickness(pad, Math.Max(40, viewH * 0.2), pad, 0);
        if (kind == emptyKey) return;
        emptyKey = kind;
        Button Add() => Ui.Pill("Add Folders…", Ui.GFolderAdd, true, AddFolders);
        EmptyHost.Content = kind switch
        {
            "ffprobe" => Placeholders.EmptyMessage(Ui.GWarn, "Minicine needs FFmpeg",
                "Minicine reads your videos with ffprobe, part of FFmpeg. Install it (winget install Gyan.FFmpeg), then restart Minicine."),
            _ when query.Length > 0 => Placeholders.EmptyMessage(Ui.GSearch, $"No results for “{query}”",
                "Check the spelling, or try a show, a film or an actor’s name.",
                Ui.Pill("Clear Search", Ui.GClose, false, () => { Search.Text = ""; FocusSearch(); })),
            "roots" => Placeholders.EmptyMessage(Ui.GFilm, "Bring your films and shows",
                "Choose the folders where your videos are. Minicine finds the films, shows and episodes, and adds posters and details.", Add()),
            _ when Lib.Titles.Count == 0 => Placeholders.EmptyMessage(Ui.GFilm, "No videos yet",
                $"Nothing to play in {folders} so far. Videos show up here as soon as they’re added.",
                Add(), Ui.Pill("Change Folders…", Ui.GSettings, false, OpenSettings)),
            _ => Placeholders.EmptyMessage(Ui.GFilm, "Nothing here yet",
                $"No {TabNames.First(x => x.Tab == tab).Name.ToLowerInvariant()} in your folders yet. They show up here as soon as they’re added."),
        };
    }

    /// Adds folders chosen in the folder picker (and scans them).
    public void AddFolders()
    {
        var dlg = new Microsoft.Win32.OpenFolderDialog { Title = "Choose folders with videos", Multiselect = true };
        if (dlg.ShowDialog(this) != true) return;
        var roots = Lib.Settings.Roots.ToList();
        foreach (var f in dlg.FolderNames)
            if (!roots.Contains(f, StringComparer.OrdinalIgnoreCase)) roots.Add(f);
        Lib.SetRoots(roots);
        Refresh();
    }

    // ---------- minicine:// links and commands from the minicine command ----------

    bool libraryStarted;
    readonly List<string> pendingLinks = [];

    /// A minicine:// link, from the command line or forwarded by a second launch. Held until the first scan is done.
    public async Task HandleLink(string link)
    {
        if (!libraryStarted) { pendingLinks.Add(link); return; }
        try { await Links.HandleAsync(Lib, link); }
        catch (Exception e) { App.Log(e); }
    }

    /// ("open", title id) shows that title's details; ("search", text) searches for it.
    void OnCommand(string kind, string arg)
    {
        Chrome.BringToFront(this);
        if (ConfirmHost.Content is not null) closeConfirm?.Invoke();
        if (kind == "open")
        {
            if (Lib.Titles.FirstOrDefault(t => t.Id == arg) is not { } t) return;
            if (detail is not null && detail.TitleId != t.Id) CloseDetails();
            if (detail is null) OpenDetails(t);
        }
        else if (kind == "search")
        {
            CloseDetails();
            Search.Text = arg;
            Search.Focus();
            Search.CaretIndex = Search.Text.Length;
        }
    }

    void BuildRows(List<(string? Header, string Section, List<Title> Titles, bool Strip)> rows)
    {
        var focused = FocusManager.GetFocusedElement(this) as CardView;
        var focusKey = focused?.Key;
        var (focusRow, focusCol) = focused is null ? (-1, -1) : (focused.Row, focused.Col);

        // Detach every card from its old parent before reusing it.
        foreach (var s in strips.Values) s.Clear();
        foreach (var p in gridPanels) p.Children.Clear();
        gridPanels.Clear();
        RowsPanel.Children.Clear();
        nav.Clear();

        var usedCards = new HashSet<string>();
        var usedStrips = new HashSet<string>();
        foreach (var row in rows)
        {
            var r = nav.Count;
            var list = new List<CardView>();
            var width = row.Strip ? cardW : gridW;
            for (var c = 0; c < row.Titles.Count; c++)
            {
                var t = row.Titles[c];
                var k = row.Section + "\u001f" + t.Id;
                if (cards.TryGetValue(k, out var card)) { card.Resize(width); card.Update(t); }
                else cards[k] = card = new CardView(this, t, k, width);
                card.Row = r; card.Col = c;
                usedCards.Add(k);
                list.Add(card);
            }
            nav.Add(list);

            if (row.Strip)
            {
                if (!strips.TryGetValue(row.Section, out var strip)) strips[row.Section] = strip = new StripRow(this);
                usedStrips.Add(row.Section);
                strip.RowIndex = r;
                strip.Layout(row.Header ?? row.Section, pad, cardW);
                foreach (var card in list) strip.Add(card);
                RowsPanel.Children.Add(strip);
            }
            else
            {
                if (row.Header is { } h)
                {
                    var head = Ui.Text(h, 19, FontWeights.SemiBold);
                    head.Margin = new Thickness(pad, 8, pad, 0);
                    RowsPanel.Children.Add(head);
                }
                var panel = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(pad, 10, pad, 14) };
                KeyboardNavigation.SetDirectionalNavigation(panel, KeyboardNavigationMode.None);
                for (var c = 0; c < list.Count; c++)
                {
                    list[c].Margin = new Thickness(0, 0, c == list.Count - 1 ? 0 : Gap, 0);
                    panel.Children.Add(list[c]);
                }
                gridPanels.Add(panel);
                RowsPanel.Children.Add(panel);
            }
        }
        foreach (var k in cards.Keys.Where(k => !usedCards.Contains(k)).ToList()) cards.Remove(k);
        foreach (var k in strips.Keys.Where(k => !usedStrips.Contains(k)).ToList()) strips.Remove(k);

        // Keep keyboard focus on the same title (or the same spot) across rebuilds.
        if (focusKey is null || detail is not null) return;
        CardView? target = cards.GetValueOrDefault(focusKey);
        if (target is null && nav.Count > 0)
        {
            var rr = Math.Clamp(focusRow, 0, nav.Count - 1);
            if (nav[rr].Count > 0) target = nav[rr][Math.Clamp(focusCol, 0, nav[rr].Count - 1)];
        }
        if (target is null) return;
        if (IsActive) target.Focus();
        else FocusManager.SetFocusedElement(this, target);      // don't pull focus while the player is in front; it returns on activation
    }

    // ---------- scrolling focused things into view (smoothly, clear of the top bar) ----------

    void OnPageBringIntoView(object sender, RequestBringIntoViewEventArgs e)
    {
        if (e.TargetObject is not FrameworkElement fe || !fe.IsDescendantOf(Page)) return;
        e.Handled = true;
        EnsureVisible(fe, fe is CardView cv ? cv.Row : -1);
    }

    public void EnsureVisible(FrameworkElement fe, int row)
    {
        if (row == 0 && hero is not null) { Scroller.AnimateVertical(0); return; }
        if (Ui.Ancestor<HeroView>(fe) is not null) { Scroller.AnimateVertical(0); return; }
        Rect bounds;
        try { bounds = fe.TransformToAncestor(Page).TransformBounds(new Rect(fe.RenderSize)); } catch (InvalidOperationException) { return; }
        var topRoom = fe is StripRow ? 70 : 110;                                // top bar (+ a grid header)
        var bottomRoom = 30 + (NowPlayingHost.Visibility == Visibility.Visible ? 110 : 0) + (CastingHost.Visibility == Visibility.Visible ? 110 : 0);
        var off = Scroller.VerticalOffset;
        var view = Scroller.ViewportHeight;
        if (bounds.Top - topRoom < off) Scroller.AnimateVertical(bounds.Top - topRoom);
        else if (bounds.Bottom + bottomRoom > off + view) Scroller.AnimateVertical(Math.Min(bounds.Top - topRoom, bounds.Bottom + bottomRoom - view));
    }

    // Horizontal wheel / two-finger sideways swipe: scroll the strip under the pointer.
    IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        const int WM_MOUSEHWHEEL = 0x020E;
        if (msg != WM_MOUSEHWHEEL || detail is not null) return IntPtr.Zero;
        var delta = (short)((wParam.ToInt64() >> 16) & 0xFFFF);
        for (var d = Root.InputHitTest(Mouse.GetPosition(Root)) as DependencyObject; d is not null;
             d = d is Visual ? VisualTreeHelper.GetParent(d) : LogicalTreeHelper.GetParent(d))
        {
            if (d is SmoothScrollViewer { Strip: true } strip) { strip.HorizontalWheel(delta); handled = true; break; }
        }
        return IntPtr.Zero;
    }

    // ---------- tabs, search, settings ----------

    void SelectTab(Tab t)
    {
        tab = t;
        if (Search.Text.Length > 0) Search.Text = "";      // also refreshes
        layoutKey = null;
        Refresh();
        Scroller.Stop();
        Scroller.ScrollToVerticalOffset(0);
        FocusFirstCard();
    }

    void OnSearchChanged()
    {
        var q = Search.Text.Trim();
        UpdateSearchHints();
        if (q == query) return;
        query = q;
        Refresh();
        Scroller.Stop();
        Scroller.ScrollToVerticalOffset(0);
    }

    void UpdateSearchHints()
    {
        SearchHint.Visibility = Search.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        SlashHint.Visibility = Search.Text.Length == 0 && !Search.IsKeyboardFocused ? Visibility.Visible : Visibility.Collapsed;
        ClearSearch.Visibility = Search.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    void FocusSearch() { Search.Focus(); Search.SelectAll(); }

    void FocusFirstCard()
    {
        // Cards added in this same pass may not be focusable until layout has run: retry once after it.
        if (nav.Count > 0 && nav[0].Count > 0 && nav[0][0].Focus()) return;
        Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, () =>
        {
            if (nav.Count > 0 && nav[0].Count > 0) nav[0][0].Focus();
        });
    }

    public void OpenSettings()
    {
        if (OwnedWindows.OfType<SettingsWindow>().FirstOrDefault() is { } open) { open.Activate(); return; }
        var w = new SettingsWindow(Lib) { Owner = this };
        w.ShowDialog();
        Refresh();
    }

    // ---------- details & confirm ----------

    public void OpenDetails(Title t)
    {
        if (detail is not null) return;
        lastFocusKey = (FocusManager.GetFocusedElement(this) as CardView)?.Key;
        detail = new DetailView(this, t);
        DetailHost.Content = detail;
        NowPlayingHost.Visibility = Visibility.Collapsed;
        UpdateTrailer();
    }

    public void CloseDetails()
    {
        if (detail is null) return;
        detail = null;
        DetailHost.Content = null;
        Refresh();
        if (lastFocusKey is not null && cards.TryGetValue(lastFocusKey, out var card)) card.Focus();
        else FocusFirstCard();
    }

    public void ConfirmTrash(Title t)
    {
        var list = t.Type == TitleType.Show ? (IReadOnlyList<Item>)t.Episodes.ToList() : [t.Item];
        var returnFocus = Keyboard.FocusedElement as IInputElement;

        var dialog = new Grid();
        KeyboardNavigation.SetTabNavigation(dialog, KeyboardNavigationMode.Cycle);
        dialog.Children.Add(new Border { Background = Ui.BlackA(0.6) });
        var box = new Border
        {
            Width = 460, Background = Ui.Panel, CornerRadius = new CornerRadius(12), Padding = new Thickness(26, 22, 26, 20),
            BorderBrush = Ui.WhiteA(0.1), BorderThickness = new Thickness(1), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        var stack = new StackPanel();
        stack.Children.Add(Ui.Text($"Move “{t.DisplayTitle}” to the Recycle Bin?", 17, FontWeights.SemiBold, wrap: true));
        var msg = Ui.Text(Lib.TrashDescription(list), 13, color: Ui.Dim, wrap: true);
        msg.Margin = new Thickness(0, 8, 0, 20);
        stack.Children.Add(msg);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };

        void Close()
        {
            ConfirmHost.Content = null;
            closeConfirm = null;
            if (returnFocus is UIElement u && u.IsVisible) u.Focus(); else FocusFirstCard();
        }
        closeConfirm = Close;
        var cancel = Ui.Button("Cancel", null, Close);
        var move = Ui.Button(t.Type == TitleType.Show ? "Move show to Recycle Bin" : "Move to Recycle Bin", "DangerButton", async () =>
        {
            ConfirmHost.Content = null;
            closeConfirm = null;
            if (detail?.TitleId == t.Id) CloseDetails();
            else if (returnFocus is UIElement u && u.IsVisible) u.Focus();
            try { await Lib.TrashAsync(list); }
            catch (Exception e) { App.Log(e); Lib.ShowToast("Couldn’t move to the Recycle Bin"); }
        });
        move.Margin = new Thickness(10, 0, 0, 0);
        buttons.Children.Add(cancel);
        buttons.Children.Add(move);
        stack.Children.Add(buttons);
        box.Child = stack;
        dialog.Children.Add(box);
        ConfirmHost.Content = dialog;
        Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Input, () => cancel.Focus());
    }

    // ---------- keyboard ----------

    void OnPreviewTextInput(object sender, TextCompositionEventArgs e)
    {
        if (e.Text == "/" && Keyboard.FocusedElement is not TextBox && detail is null && ConfirmHost.Content is null)
        {
            FocusSearch();
            e.Handled = true;
        }
    }

    void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var ctrl = Keyboard.Modifiers.HasFlag(ModifierKeys.Control);

        if (ConfirmHost.Content is not null)
        {
            if (key == Key.Escape) { closeConfirm?.Invoke(); e.Handled = true; }
            return;
        }
        if (key == Key.F5 || (ctrl && key == Key.R)) { _ = Lib.ScanAsync(); e.Handled = true; return; }
        if (ctrl && key == Key.OemComma) { OpenSettings(); e.Handled = true; return; }
        if (detail is not null) { detail.HandleKey(e); return; }
        if (ctrl && key == Key.F) { FocusSearch(); e.Handled = true; return; }

        var focused = Keyboard.FocusedElement as DependencyObject;
        if (focused == Search)
        {
            if (key == Key.Escape) { Search.Text = ""; FocusFirstCard(); e.Handled = true; }
            else if (key is Key.Down or Key.Enter) { FocusFirstCard(); e.Handled = true; }
            return;
        }
        if (key == Key.Escape && query.Length > 0) { Search.Text = ""; FocusFirstCard(); e.Handled = true; return; }
        if (key is not (Key.Left or Key.Right or Key.Up or Key.Down)) return;
        if (Keyboard.Modifiers != ModifierKeys.None) return;

        if (focused is CardView card && nav.Count > card.Row && nav[card.Row].Contains(card)) { Move(card, key); e.Handled = true; return; }
        if (Ui.Ancestor<HeroView>(focused) is not null)
        {
            if (key == Key.Down) FocusFirstCard();
            else if (key == Key.Up) FocusSearch();
            else (focused as UIElement)?.MoveFocus(new TraversalRequest(key == Key.Right ? FocusNavigationDirection.Next : FocusNavigationDirection.Previous));
            e.Handled = true;
            return;
        }
        if (focused is null || focused == this || (focused is Visual v && v.IsDescendantOf(TopBar)))
        {
            if (key == Key.Down) { FocusFirstCard(); e.Handled = true; }
        }
    }

    void Move(CardView card, Key key)
    {
        int r = card.Row, c = card.Col;
        switch (key)
        {
            case Key.Left: c = Math.Max(0, c - 1); break;
            case Key.Right: c = Math.Min(nav[r].Count - 1, c + 1); break;
            case Key.Up:
                if (r == 0)
                {
                    if (hero is not null) hero.PlayButton.Focus(); else FocusSearch();
                    return;
                }
                r--;
                break;
            case Key.Down: r = Math.Min(nav.Count - 1, r + 1); break;
        }
        if (nav[r].Count == 0) return;
        nav[r][Math.Min(c, nav[r].Count - 1)].Focus();
    }
}
