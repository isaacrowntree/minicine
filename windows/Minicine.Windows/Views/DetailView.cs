using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Threading;
using Minicine;

namespace MinicineWin;

/// In-window details panel over a dimmed page (like the Mac app): artwork + logo + Play, then meta / overview / resume /
/// audio & subtitle pickers on the left, facts on the right, and the episode list for shows. Esc or a click outside closes it.
sealed class DetailView : Grid
{
    readonly MainWindow host;
    Library Lib => host.Lib;
    public Title Title { get; private set; }
    public string TitleId => Title.Id;

    readonly Border shadow = new() { Background = Ui.Panel, CornerRadius = new CornerRadius(16) };
    readonly Border panel = new() { Background = Ui.Panel, CornerRadius = new CornerRadius(16), BorderBrush = Ui.WhiteA(0.08), BorderThickness = new Thickness(1) };
    readonly SmoothScrollViewer scroller = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, PanningMode = PanningMode.VerticalOnly };
    readonly Grid frame = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    // A glow in the artwork's colour spilling out around the panel, like light off the screen (Views.swift).
    readonly Border glow = new() { CornerRadius = new CornerRadius(40), Margin = new Thickness(-18), Opacity = 0, IsHitTestVisible = false, Background = Ui.WhiteA(0.12) };
    readonly Border wash = new() { IsHitTestVisible = false, Opacity = 0 };

    // The banner area survives rebuilds (they happen every second or so while something plays), so a trailer keeps playing.
    readonly Grid heroSlot = new() { ClipToBounds = true };
    readonly Grid trailerLayer = new() { Background = Brushes.Black, Visibility = Visibility.Collapsed };
    readonly TrailerView trailer = new() { Opacity = 0, Stage = true };
    RecapsSection? recaps;

    // Focus targets, rebuilt with the content.
    Button? playButton;
    readonly List<EpisodeRow> rows = [];
    readonly Dictionary<string, UIElement> named = [];
    readonly List<TrackCombo> combos = [];
    string? signature;
    double contentWidth;
    bool pendingRefresh;

    public DetailView(MainWindow host, Title title)
    {
        this.host = host;
        Title = title;
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetControlTabNavigation(this, KeyboardNavigationMode.Cycle);

        var dim = new Border { Background = Ui.BlackA(0.75) };
        dim.MouseLeftButtonDown += (_, e) => { e.Handled = true; host.CloseDetails(); };
        Children.Add(dim);
        Children.Add(wash);

        glow.Effect = new BlurEffect { Radius = 70, KernelType = KernelType.Gaussian, RenderingBias = RenderingBias.Performance };
        frame.Children.Add(glow);
        shadow.Effect = new DropShadowEffect { BlurRadius = 60, ShadowDepth = 20, Direction = 270, Opacity = 0.8, Color = Colors.Black };
        frame.Children.Add(shadow);
        panel.Child = scroller;
        frame.Children.Add(panel);
        var close = Ui.Button(Ui.Icon(Ui.GClose, 12), "CircleButton", host.CloseDetails, "Close (Esc)");
        close.Width = close.Height = 34;
        close.Background = Ui.BlackA(0.65);
        close.HorizontalAlignment = HorizontalAlignment.Right;
        close.VerticalAlignment = VerticalAlignment.Top;
        close.Margin = new Thickness(14);
        System.Windows.Automation.AutomationProperties.SetName(close, "Close");
        frame.Children.Add(close);
        Children.Add(frame);

        trailerLayer.Children.Add(trailer);
        var closeTrailer = Ui.Button(Ui.IconLabel(Ui.GClose, "Close", 10, 6), "PillSecondary", CloseTrailer, "Close the video");
        closeTrailer.HorizontalAlignment = HorizontalAlignment.Left;
        closeTrailer.VerticalAlignment = VerticalAlignment.Top;
        closeTrailer.Margin = new Thickness(16);
        closeTrailer.FontSize = 12;
        trailerLayer.Children.Add(closeTrailer);
        trailer.State += s =>
        {
            if (s == "playing") Ui.Fade(trailer, 1, 500);
            else if (s is "ended" || s.StartsWith("error", StringComparison.Ordinal)) CloseTrailer();
        };
        Unloaded += (_, _) => trailer.Stop();
        _ = LoadAmbient();

        panel.SizeChanged += (_, _) => panel.Clip = new RectangleGeometry(new Rect(0, 0, panel.ActualWidth, panel.ActualHeight), 16, 16);
        SizeChanged += (_, _) => Relayout();
        Loaded += (_, _) =>
        {
            Opacity = 0;
            Ui.Fade(this, 1, 180);
            Relayout();
            Dispatcher.BeginInvoke(DispatcherPriority.Input, FocusInitial);
        };
    }

    /// The glow takes the artwork's colour once it is known.
    async Task LoadAmbient()
    {
        var c = await Images.AmbientAsync(Title.Item, Title.Meta);
        var ambient = c ?? Color.FromRgb(0x29, 0x29, 0x29);
        glow.Background = new SolidColorBrush(Ui.Mix(ambient, Colors.White, 0.08));
        var radial = new RadialGradientBrush { RadiusX = 0.62, RadiusY = 0.62 };
        radial.GradientStops.Add(new GradientStop(Ui.WithAlpha(ambient, 0.4), 0));
        radial.GradientStops.Add(new GradientStop(Ui.WithAlpha(ambient, 0.12), 0.5));
        radial.GradientStops.Add(new GradientStop(Colors.Transparent, 1));
        wash.Background = radial;
        Ui.Fade(glow, 0.55, 600);
        Ui.Fade(wash, 1, 600);
    }

    // ---------- trailer / recap in the banner, with sound and YouTube's controls ----------

    void PlayVideo(string id)
    {
        trailer.BeginAnimation(OpacityProperty, null);
        trailer.Opacity = 0;
        trailerLayer.Visibility = Visibility.Visible;
        trailerLayer.Opacity = 0;
        Ui.Fade(trailerLayer, 1, 300);
        trailer.Play(id, muted: false, controls: true);
        scroller.AnimateVertical(0);
    }

    void CloseTrailer()
    {
        trailer.Stop();
        trailerLayer.Visibility = Visibility.Collapsed;
    }

    public bool TrailerOpen => trailerLayer.Visibility == Visibility.Visible;

    void Relayout()
    {
        if (ActualWidth <= 0) return;
        var w = Math.Floor(Math.Min(1020, ActualWidth - 60));
        scroller.MaxHeight = Math.Max(200, ActualHeight - 70);
        if (Math.Abs(w - contentWidth) > 0.5) { contentWidth = w; frame.Width = w; Rebuild(force: true); }
    }

    void FocusInitial()
    {
        var i = Title.Type == TitleType.Show ? Title.Episodes.FindIndex(e => e.Id == Title.Item.Id) : -1;
        if (i >= 0 && i < rows.Count) rows[i].Focus();
        else playButton?.Focus();
    }

    /// Called whenever the library changes. Rebuilds only when something shown changed, keeping scroll and focus.
    public void Refresh(Title t)
    {
        Title = t;
        if (combos.Any(c => c.IsDropDownOpen) || ContextMenuOpen) { pendingRefresh = true; return; }
        Rebuild(force: false);
    }

    bool ContextMenuOpen => named.Values.OfType<FrameworkElement>().Any(e => e.ContextMenu?.IsOpen == true) || rows.Any(r => r.MenuOpen);

    string Signature()
    {
        var t = Title; var it = t.Item;
        var c = Lib.TrackChoiceFor(it);
        var eps = string.Join(",", t.Episodes.Select(e => $"{e.Id}:{(e.Watched ? 1 : 0)}:{(int)e.Resume}"));
        return $"{contentWidth}|{t.Id}|{it.Id}|{(int)it.Resume}|{it.Watched}|{t.Played is null}|{t.Meta?.Version}|{t.Meta?.BackdropPath}|{t.Meta?.LogoPath}|{t.Meta?.Episodes?.Count}" +
               $"|{c.Audio?.N}|{c.Sub?.N}|{c.SubOff}|{c.Source}|{c.Note}|{Lib.PatternCount(it)}|{eps}";
    }

    void Rebuild(bool force)
    {
        if (contentWidth <= 0) return;
        var sig = Signature();
        if (!force && sig == signature) return;
        signature = sig;
        pendingRefresh = false;

        string? focusKey = named.FirstOrDefault(kv => kv.Value.IsKeyboardFocusWithin).Key;
        if (focusKey is null && rows.FirstOrDefault(r => r.IsKeyboardFocusWithin) is { } focusedRow) focusKey = "ep:" + focusedRow.Item.Id;
        var offset = scroller.VerticalOffset;

        named.Clear(); rows.Clear(); combos.Clear(); playButton = null;
        scroller.Content = Build(contentWidth);
        scroller.UpdateLayout();
        scroller.ScrollToVerticalOffset(offset);
        if (focusKey is not null)
        {
            UIElement? target = focusKey.StartsWith("ep:") ? rows.FirstOrDefault(r => "ep:" + r.Item.Id == focusKey)
                                : named.GetValueOrDefault(focusKey);
            target?.Focus();
        }
    }

    UIElement Build(double w)
    {
        var t = Title; var it = t.Item;
        var root = new StackPanel();
        // Detach the persistent banner slot and recaps from the old content before reusing them.
        if (heroSlot.Parent is Panel old) old.Children.Remove(heroSlot);
        if (recaps?.Parent is Panel oldRecaps) oldRecaps.Children.Remove(recaps);
        heroSlot.Children.Clear();
        heroSlot.Height = Math.Round(w * 0.48);
        heroSlot.Children.Add(Hero(it, w, heroSlot.Height));
        heroSlot.Children.Add(trailerLayer);
        root.Children.Add(heroSlot);

        var body = new StackPanel { Margin = new Thickness(40, 4, 40, 40) };
        var columns = new Grid();
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(270) });

        var left = new StackPanel();
        var meta = Ui.MetaLine(t, imdb: true);
        meta.Margin = new Thickness(0, 0, 0, 14);
        left.Children.Add(meta);
        if (t.Meta?.Overview is { Length: > 0 } o)
        {
            var ov = Ui.Text(o, 16, color: Ui.WhiteA(0.88), wrap: true);
            ov.LineHeight = 23;
            ov.Margin = new Thickness(0, 0, 0, 14);
            left.Children.Add(ov);
        }
        if (it.InProgress) left.Children.Add(ResumeLine(it));
        if (it.AudioTracks.Count > 1 || it.SubTracks.Count > 0) left.Children.Add(TrackPanel(it));
        columns.Children.Add(left);

        var facts = Facts(it);
        Grid.SetColumn(facts, 2);
        columns.Children.Add(facts);
        body.Children.Add(columns);

        if (t.Type == TitleType.Show)
        {
            var season = it.Season ?? 1;
            if (recaps?.Key != $"{t.DisplayTitle}|{season}") recaps = new RecapsSection(t.DisplayTitle, season, v => PlayVideo(v.Id));
            body.Children.Add(recaps);
            body.Children.Add(Episodes());
        }
        root.Children.Add(body);
        return root;
    }

    // ---------- hero: artwork, logo, and the two things you came here to do ----------

    Grid Hero(Item it, double w, double h)
    {
        var t = Title;
        var g = new Grid { Height = h, ClipToBounds = true };
        var img = new Image { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Images.Artwork(img, it, t.Meta, w);
        g.Children.Add(new Border { Background = Ui.Bg });
        g.Children.Add(img);
        g.Children.Add(new Border
        {
            IsHitTestVisible = false,
            Background = Ui.Gradient(new Point(0, 1), new Point(0, 0), (Ui.PanelColor, 0), (Ui.WithAlpha(Ui.PanelColor, 0.6), 0.25), (Ui.WithAlpha(Ui.PanelColor, 0), 0.6)),
        });
        g.Children.Add(new Border
        {
            IsHitTestVisible = false,
            Background = Ui.Gradient(new Point(0, 0), new Point(1, 0), (Ui.WithAlpha(Ui.PanelColor, 0.7), 0), (Ui.WithAlpha(Ui.PanelColor, 0), 0.55)),
        });

        var info = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(40, 0, 40, 22) };
        if (t.Meta?.LogoPath is { } logo && File.Exists(logo))
        {
            var li = new Image { Stretch = Stretch.Uniform, MaxWidth = 400, MaxHeight = 120, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 16) };
            RenderOptions.SetBitmapScalingMode(li, BitmapScalingMode.HighQuality);
            Images.Logo(li, logo);
            info.Children.Add(li);
        }
        else
        {
            var name = Ui.Text(t.DisplayTitle, 42, FontWeights.Bold, wrap: true);
            name.FontFamily = Ui.DisplayFont;
            name.MaxWidth = w - 140;
            name.Margin = new Thickness(0, 0, 0, 12);
            info.Children.Add(name);
        }
        if (t.Type == TitleType.Show)
        {
            var headline = Ui.Text(EpisodeHeadline(it), 13, FontWeights.SemiBold, Ui.WhiteA(0.85));
            headline.Margin = new Thickness(0, 0, 0, 16);
            info.Children.Add(headline);
        }

        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        playButton = Ui.Pill(t.PlayLabel, Ui.GPlay, true, () => Lib.Play(it));
        named["play"] = playButton;
        buttons.Children.Add(playButton);
        if (it.InProgress)
        {
            var start = Ui.Pill("From the start", Ui.GRestart, false, () => Lib.Play(it, fromStart: true));
            start.Margin = new Thickness(10, 0, 0, 0);
            named["start"] = start;
            buttons.Children.Add(start);
        }
        if (t.Meta?.Trailers is { Count: > 0 } trailers && TrailerView.Available)
        {
            var tr = Ui.Pill("Trailer", Ui.GVideo, false, () => PlayVideo(trailers[0]));
            tr.Margin = new Thickness(10, 0, 0, 0);
            named["trailer"] = tr;
            buttons.Children.Add(tr);
        }
        Button? more = null;
        more = Ui.Button(Ui.Icon(Ui.GMore, 15), "CircleButton", () => Menus.Popup(more!, m => Menus.FillTitle(m, Title, host, withInfo: false)), "More");
        System.Windows.Automation.AutomationProperties.SetName(more, "More");
        more.Margin = new Thickness(10, 0, 0, 0);
        named["more"] = more;
        buttons.Children.Add(more);
        info.Children.Add(buttons);
        g.Children.Add(info);
        return g;
    }

    string EpisodeHeadline(Item it)
    {
        var name = Title.Meta?.EpisodeFor(it.Season, it.Episode)?.Name;
        var lead = it.InProgress ? "Continue" : Title.Played is not null ? "Up next" : "Start with";
        return $"{lead}  ·  {it.EpLabel}" + (name is { Length: > 0 } ? $"  ·  {name}" : "");
    }

    static StackPanel ResumeLine(Item it)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 14) };
        var bar = Ui.Progress(it.Progress, 4);
        bar.Width = 160;
        bar.VerticalAlignment = VerticalAlignment.Center;
        bar.Clip = new RectangleGeometry(new Rect(0, 0, 160, 4), 2, 2);
        p.Children.Add(bar);
        var text = Ui.Text($"{Util.Clock(it.Resume)} of {Util.Clock(it.Probe.Duration)} · {Ui.Left(it)}", 13, color: Ui.Dim);
        text.Margin = new Thickness(12, 0, 0, 0);
        p.Children.Add(text);
        return p;
    }

    // ---------- audio / subtitles ----------

    StackPanel TrackPanel(Item it)
    {
        var c = Lib.TrackChoiceFor(it);
        var audio = c.Audio ?? it.AudioTracks.FirstOrDefault(t => t.IsDefault) ?? it.AudioTracks.FirstOrDefault();
        Track? sub = c.SubOff ? null : c.Sub ?? (c.Source == TrackSource.FileDefault ? it.SubTracks.FirstOrDefault(t => t.IsDefault) : null);

        var panelStack = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
        var pickers = new WrapPanel();

        var audioBox = Picker("Audio", Ui.GVolume, it.AudioTracks, audio, allowOff: false);
        audioBox.SelectionChanged += (_, _) =>
        {
            if (audioBox.SelectedItem is ComboBoxItem { Tag: Track t }) Lib.SetTrackRule(it, t, sub, subOff: sub is null && c.SubOff);
        };
        named["audio"] = audioBox;
        pickers.Children.Add(audioBox);

        var subBox = Picker("Subtitles", Ui.GSubs, it.SubTracks, sub, allowOff: true);
        subBox.SelectionChanged += (_, _) =>
        {
            if (subBox.SelectedItem is not ComboBoxItem chosen) return;
            var t = chosen.Tag as Track;
            Lib.SetTrackRule(it, audio, t, subOff: t is null);
        };
        named["sub"] = subBox;
        pickers.Children.Add(subBox);
        panelStack.Children.Add(pickers);

        var status = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 0) };
        var unsure = c.Source == TrackSource.Unsure;
        var (glyph, color) = c.Source switch
        {
            TrackSource.Pattern or TrackSource.Show => (Ui.GDone, Ui.Accent),
            TrackSource.Auto => (Ui.GAuto, Ui.Accent),
            TrackSource.Unsure => (Ui.GWarn, Ui.Warn),
            _ => (Ui.GFile, Ui.Dim),
        };
        status.Children.Add(Ui.Icon(glyph, 12, color));
        var line = Ui.Text(c.Status(Lib.PatternCount(it)), 12, color: unsure ? Ui.Warn : Ui.Dim, wrap: true);
        line.Margin = new Thickness(7, 0, 0, 0);
        line.MaxWidth = 520;
        status.Children.Add(line);
        if (c.Source is TrackSource.Pattern or TrackSource.Show)
        {
            var reset = Ui.Button("Reset", "LinkButton", () => Lib.ClearTrackRule(it));
            reset.FontSize = 12;
            reset.Margin = new Thickness(10, 0, 0, 0);
            reset.VerticalAlignment = VerticalAlignment.Center;
            named["reset"] = reset;
            status.Children.Add(reset);
        }
        status.ToolTip = "Changing audio or subtitles here (or in the player while it plays) sets them for every file with the same set of tracks.";
        panelStack.Children.Add(status);
        return panelStack;
    }

    TrackCombo Picker(string caption, string glyph, IReadOnlyList<Track> tracks, Track? selected, bool allowOff)
    {
        var box = new TrackCombo { Caption = caption, Glyph = glyph, Margin = new Thickness(0, 0, 10, 4), MinWidth = 150, IsEnabled = tracks.Count > 0, ToolTip = caption };
        System.Windows.Automation.AutomationProperties.SetName(box, caption);
        var index = -1;
        if (allowOff)
        {
            box.Items.Add(new ComboBoxItem { Content = "Off", Tag = null });
            if (selected is null) index = 0;
        }
        foreach (var t in tracks)
        {
            if (selected is not null && t.N == selected.N) index = box.Items.Count;
            box.Items.Add(new ComboBoxItem { Content = $"{t.N}. {t.Label}", Tag = t });
        }
        box.SelectedIndex = index;                 // before the handler is attached: no rule is saved for the initial state
        box.Display = selected?.ShortName(tracks) ?? (allowOff ? "Off" : "—");
        box.DropDownClosed += (_, _) => { if (pendingRefresh) Dispatcher.BeginInvoke(() => Refresh(Title)); };
        combos.Add(box);
        return box;
    }

    // ---------- facts ----------

    StackPanel Facts(Item it)
    {
        var t = Title;
        var p = new StackPanel();
        void Fact(string label, string value, (string, Action)? link = null)
        {
            var f = new StackPanel { Margin = new Thickness(0, 0, 0, 11) };
            f.Children.Add(Ui.Text(label, 12, color: Ui.Dim));
            var v = Ui.Text(value, 13.5, color: Ui.WhiteA(0.92), wrap: true);
            v.Margin = new Thickness(0, 2, 0, 0);
            f.Children.Add(v);
            if (link is { } l)
            {
                var b = Ui.Button(l.Item1, "LinkButton", l.Item2);
                b.HorizontalAlignment = HorizontalAlignment.Left;
                b.Margin = new Thickness(0, 3, 0, 0);
                named["link:" + label] = b;
                f.Children.Add(b);
            }
            p.Children.Add(f);
        }
        if (t.Meta?.Cast is { Count: > 0 } cast) p.Children.Add(new PeopleFact("Cast", cast.Take(3).ToList()));
        if (t.Meta?.Director is { Count: > 0 } dir) p.Children.Add(new PeopleFact("Director", dir.Take(2).ToList()));
        if (t.Meta?.Writer is { Count: > 0 } wr) p.Children.Add(new PeopleFact(wr.Count == 1 ? "Writer" : "Writers", wr.Take(2).ToList()));
        if (t.Meta?.Genres is { Count: > 0 } genres) Fact("Genres", string.Join(", ", genres.Take(3)));
        if (t.Type == TitleType.Show && t.Meta?.Status is { } st)
            Fact("Status", st == "Continuing" ? "Still airing" + (t.Meta.Year is { } y ? $" · since {y}" : "") : st);
        else if (t.Meta?.ReleasedText is { } rel) Fact("Released", rel);
        if (t.Meta?.Country is { } country) Fact("Country", country);
        if (t.Meta?.Awards is { } awards) Fact("Awards", awards);
        Fact("Video", it.VideoLine);
        if (it.AudioTracks.Count == 1 && it.SubTracks.Count == 0)
        {
            var a = it.AudioTracks[0];
            Fact("Audio", $"{a.Language} {(a.Channels >= 8 ? "7.1" : a.Channels >= 6 ? "5.1" : "stereo")}");
        }
        if (t.Type == TitleType.Show)
        {
            var w = t.Episodes.Count(e => e.Watched);
            Fact("In your library", Ui.Plural(t.Episodes.Count, "episode") + (w > 0 ? $" · {w} watched" : ""));
        }
        else
        {
            var ext = Path.GetExtension(it.Path).TrimStart('.').ToUpperInvariant();
            Fact("File", $"{ext} · {Util.Bytes(it.Size)}", ("Show in Explorer", () => Lib.Reveal(it)));
        }
        return p;
    }

    // ---------- episodes ----------

    StackPanel Episodes()
    {
        var t = Title;
        var seasons = t.Episodes.Where(e => e.Season is not null).Select(e => e.Season!.Value).Distinct().ToList();
        var summary = seasons.Count > 1 ? $"{seasons.Count} seasons · {Ui.Plural(t.Episodes.Count, "episode")}"
            : $"{(seasons.Count == 1 && seasons[0] == 0 ? "Specials" : $"Season {(seasons.Count == 1 ? seasons[0] : 1)}")} · {Ui.Plural(t.Episodes.Count, "episode")}";
        var p = new StackPanel { Margin = new Thickness(0, 30, 0, 0) };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 12) };
        head.Children.Add(Ui.Text("Episodes", 20, FontWeights.SemiBold));
        var s = Ui.Text(summary, 13, color: Ui.Dim);
        s.Margin = new Thickness(12, 0, 0, 2);
        s.VerticalAlignment = VerticalAlignment.Bottom;
        head.Children.Add(s);
        p.Children.Add(head);
        foreach (var e in t.Episodes)
        {
            var row = new EpisodeRow(e, t.Meta?.EpisodeFor(e.Season, e.Episode), Lib) { Margin = new Thickness(0, 0, 0, 6) };
            rows.Add(row);
            p.Children.Add(row);
        }
        return p;
    }

    // ---------- keyboard (MainWindow forwards PreviewKeyDown while the panel is open) ----------

    public void HandleKey(KeyEventArgs e)
    {
        // An open track list or "…" menu handles its own keys (including Esc). Its items live in a popup,
        // outside this visual tree, so check the controls rather than walking up from the focused element.
        if (combos.Any(c => c.IsDropDownOpen) || ContextMenuOpen) return;
        var combo = Ui.Ancestor<TrackCombo>(Keyboard.FocusedElement as DependencyObject);
        switch (e.Key)
        {
            case Key.Escape:
                if (TrailerOpen) CloseTrailer(); else host.CloseDetails();
                e.Handled = true;
                return;
            case Key.Enter or Key.Space when combo is not null:
                combo.IsDropDownOpen = true; e.Handled = true; return;
            case Key.Up or Key.Down:
            {
                // Up/Down walk Play → episode 1 → episode 2 …; they never change a closed track picker by accident.
                var list = new List<UIElement>();
                if (playButton is not null) list.Add(playButton);
                list.AddRange(rows);
                if (list.Count == 0) return;
                var i = list.FindIndex(x => x.IsKeyboardFocusWithin);
                var next = i >= 0 ? Math.Clamp(i + (e.Key == Key.Down ? 1 : -1), 0, list.Count - 1)
                    : e.Key == Key.Down && rows.Count > 0 ? list.IndexOf(rows[0]) : 0;
                list[next].Focus();
                e.Handled = true;
                return;
            }
        }
    }
}

/// One episode on the details panel. Click / Enter plays it; right-click for more.
sealed class EpisodeRow : ContentControl
{
    public Item Item { get; }
    readonly Library lib;
    readonly Border card = new() { CornerRadius = new CornerRadius(10), Padding = new Thickness(10), BorderThickness = new Thickness(2) };
    readonly Grid playOverlay = new() { Visibility = Visibility.Collapsed, IsHitTestVisible = false };
    readonly Button cast;
    bool pressed;

    public bool MenuOpen => ContextMenu?.IsOpen == true || cast.ContextMenu?.IsOpen == true;

    public EpisodeRow(Item item, EpisodeMeta? meta, Library lib)
    {
        Item = item;
        this.lib = lib;
        Focusable = true;
        IsTabStop = true;
        FocusVisualStyle = null;
        Cursor = Cursors.Hand;

        var g = new Grid();
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(200) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var number = Ui.Text($"{item.Episode ?? 0}", 24, FontWeights.Light, Ui.Dim);
        number.HorizontalAlignment = HorizontalAlignment.Center;
        number.VerticalAlignment = VerticalAlignment.Center;
        g.Children.Add(number);

        var pic = new Grid { Width = 200, Height = 112, Margin = new Thickness(18, 0, 18, 0), Clip = new RectangleGeometry(new Rect(0, 0, 200, 112), 6, 6) };
        pic.Children.Add(new Border { Background = Ui.Bg });
        var img = new Image { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Images.Episode(img, item, meta?.Still, 200);
        pic.Children.Add(img);
        playOverlay.Children.Add(new System.Windows.Shapes.Ellipse { Width = 44, Height = 44, Fill = Ui.BlackA(0.6), Stroke = Ui.WhiteA(0.85), StrokeThickness = 1.5 });
        var glyph = Ui.Icon(Ui.GPlay, 16);
        glyph.HorizontalAlignment = HorizontalAlignment.Center;
        glyph.Margin = new Thickness(3, 0, 0, 0);
        playOverlay.Children.Add(glyph);
        pic.Children.Add(playOverlay);
        if (item.InProgress) pic.Children.Add(Ui.Progress(item.Progress));
        Grid.SetColumn(pic, 1);
        g.Children.Add(pic);

        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var top = new DockPanel { LastChildFill = true };
        // Play on TV, per episode (dim until the row is hovered or focused, like the Mac's CastButton).
        Button? castButton = null;
        castButton = Ui.Button(Ui.Icon(Ui.GTv, 13), "CircleButton", () => Menus.Popup(castButton!, m => Menus.FillPlayOnTV(m.Items, Item, lib)), "Play on TV");
        castButton.Width = castButton.Height = 28;
        castButton.Background = Brushes.Transparent;
        castButton.Margin = new Thickness(8, -4, 0, -4);
        castButton.Focusable = false;
        System.Windows.Automation.AutomationProperties.SetName(castButton, "Play on TV");
        cast = castButton;
        DockPanel.SetDock(cast, Dock.Right);
        top.Children.Add(cast);
        var dur = Ui.Text(item.InProgress ? Ui.Left(item) : Util.Duration(item.Probe.Duration), 13, color: Ui.Dim);
        dur.Margin = new Thickness(8, 0, 0, 0);
        dur.VerticalAlignment = VerticalAlignment.Center;
        DockPanel.SetDock(dur, Dock.Right);
        top.Children.Add(dur);
        var nameRow = new StackPanel { Orientation = Orientation.Horizontal };
        var name = Ui.Text(meta?.Name is { Length: > 0 } n ? n : $"Episode {item.Episode ?? 0}", 15, FontWeights.SemiBold);
        nameRow.Children.Add(name);
        if (item.Watched)
        {
            var tick = Ui.WatchedTick(15);
            tick.Margin = new Thickness(8, 0, 0, 0);
            nameRow.Children.Add(tick);
        }
        top.Children.Add(nameRow);
        text.Children.Add(top);
        var aired = meta?.AiredText;
        var rating = meta?.Rating is { } r && r > 0 ? Ui.Rating(r) : null;
        if (aired is not null || rating is not null)
        {
            var when = Ui.Text(string.Join("     ", new[] { aired, rating }.Where(x => x is not null)), 12, color: Ui.Dim);
            when.Margin = new Thickness(0, 4, 0, 0);
            text.Children.Add(when);
        }
        if (meta?.Overview is { Length: > 0 } o)
        {
            var ov = Ui.Text(o, 13, color: Ui.WhiteA(0.7), maxLines: 3);
            ov.Margin = new Thickness(0, 5, 0, 0);
            text.Children.Add(ov);
        }
        Grid.SetColumn(text, 2);
        g.Children.Add(text);

        card.Child = g;
        Content = card;
        System.Windows.Automation.AutomationProperties.SetName(this, $"Episode {item.Episode}, {name.Text}");
        Menus.Attach(this, m => Menus.FillEpisode(m, Item, lib));
        MouseEnter += (_, _) => Visuals();
        MouseLeave += (_, _) => { pressed = false; Visuals(); };
        GotKeyboardFocus += (_, _) => Visuals();
        LostKeyboardFocus += (_, _) => Visuals();
        Visuals();
    }

    void Visuals()
    {
        var on = IsMouseOver || IsKeyboardFocused;
        card.Background = Ui.WhiteA(on ? 0.06 : 0.02);
        card.BorderBrush = IsKeyboardFocused ? Ui.Accent : Brushes.Transparent;
        playOverlay.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        cast.Opacity = on ? 1 : 0.35;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        pressed = true;
        Focus();
        e.Handled = true;
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (!pressed) return;
        pressed = false;
        e.Handled = true;
        lib.Play(Item);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (!e.Handled && e.Key == Key.Enter) { lib.Play(Item); e.Handled = true; }
    }
}
