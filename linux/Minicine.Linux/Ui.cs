namespace Minicine.Linux;

/// Small widget builders shared by every screen.
static class Ui
{
    public static Gtk.Label Label(string text, string? css = null, float xalign = 0)
    {
        var l = Gtk.Label.New(text);
        l.SetXalign(xalign);
        if (css is not null) foreach (var c in css.Split(' ', StringSplitOptions.RemoveEmptyEntries)) l.AddCssClass(c);
        return l;
    }

    public static Gtk.Label Wrapped(string text, string? css = null, int lines = 0)
    {
        var l = Label(text, css);
        l.SetWrap(true);
        l.SetWrapMode(Pango.WrapMode.WordChar);
        if (lines > 0) { l.SetLines(lines); l.SetEllipsize(Pango.EllipsizeMode.End); }
        return l;
    }

    public static Gtk.Label Ellipsized(string text, string? css = null)
    {
        var l = Label(text, css);
        l.SetEllipsize(Pango.EllipsizeMode.End);
        l.SetSingleLineMode(true);
        return l;
    }

    public static Gtk.Box Box(Gtk.Orientation o, int spacing, string? css = null)
    {
        var b = Gtk.Box.New(o, spacing);
        if (css is not null) foreach (var c in css.Split(' ', StringSplitOptions.RemoveEmptyEntries)) b.AddCssClass(c);
        return b;
    }
    public static Gtk.Box H(int spacing = 0, string? css = null) => Box(Gtk.Orientation.Horizontal, spacing, css);
    public static Gtk.Box V(int spacing = 0, string? css = null) => Box(Gtk.Orientation.Vertical, spacing, css);

    public static Gtk.Image Icon(string name, int size = 16, string? css = null)
    {
        var i = Gtk.Image.NewFromIconName(name);
        i.SetPixelSize(size);
        if (css is not null) i.AddCssClass(css);
        return i;
    }

    const string InfoSvg = "<svg xmlns='http://www.w3.org/2000/svg' width='64' height='64' viewBox='0 0 16 16'>" +
        "<circle cx='8' cy='8' r='6.5' fill='none' stroke='#fff' stroke-width='1.5'/>" +
        "<rect x='7.25' y='6.8' width='1.5' height='4.8' rx='.75' fill='#fff'/><circle cx='8' cy='4.8' r='.95' fill='#fff'/></svg>";
    static Gdk.Texture? info;
    static bool infoTried;

    /// White "i in a circle" (Adwaita 46 draws dialog-information as a lightbulb).
    public static Gtk.Image InfoIcon(int size)
    {
        if (!infoTried)
        {
            infoTried = true;
            try
            {
                var f = Path.Combine(Path.GetTempPath(), "minicine-info.svg");
                File.WriteAllText(f, InfoSvg);
                info = Gdk.Texture.NewForPixbuf(GdkPixbuf.Pixbuf.NewFromFileAtScale(f, 64, 64, true)!);
            }
            catch { }
        }
        var img = info is null ? Gtk.Image.NewFromIconName("dialog-information-symbolic") : Gtk.Image.NewFromPaintable(info);
        img.SetPixelSize(size);
        return img;
    }

    public static Gtk.Widget Spacer()
    {
        var s = Gtk.Box.New(Gtk.Orientation.Horizontal, 0);
        s.SetHexpand(true);
        return s;
    }

    public static Gtk.Box Badges(Item it, int max = 9, bool solid = false)
    {
        var box = H(5);
        box.SetValign(Gtk.Align.Center);
        foreach (var b in it.Badges.Take(max))
        {
            var l = Label(b, "badge");
            if (b.Contains("HDR") || b.Contains("HLG") || b.Contains("DOLBY")) l.AddCssClass("hdr");
            if (solid) l.AddCssClass("solid");
            box.Append(l);
        }
        return box;
    }

    public static string Plural(int n, string word) => $"{n} {word}{(n == 1 ? "" : "s")}";

    /// 2025  ★ 7.0  1h 54m  [4K] [DOLBY VISION] …  On a title's page (`full`) the rating is an IMDb badge that opens it there.
    public static Gtk.Box MetaLine(Title t, bool full = false)
    {
        var box = H(10, "meta-line");
        if (t.DisplayYear is { } y) box.Append(Label(y.ToString()));
        if (t.Meta?.Rating is > 0 and var r)
        {
            if (full && t.Meta?.ImdbUrl is { } url)
            {
                var c = H(5);
                c.Append(Label("IMDb", "imdb-tag"));
                c.Append(Label($"{r:0.0}", "imdb-rating"));
                c.Append(Label("↗", "imdb-arrow"));
                var b = LinkButton(c, url, "Open on IMDb");
                b.SetValign(Gtk.Align.Center);
                box.Append(b);
            }
            else box.Append(Label($"★ {r:0.0}"));
        }
        box.Append(Label(t.Type == TitleType.Show ? Plural(t.Episodes.Count, "episode") : Util.Duration(t.Item.Probe.Duration)));
        box.Append(Badges(t.Item));
        return box;
    }

    public static Gtk.ProgressBar Progress(double v, string css = "minicine-progress")
    {
        var p = Gtk.ProgressBar.New();
        p.AddCssClass(css);
        p.SetFraction(Math.Clamp(v, 0, 1));
        return p;
    }

    public static Gtk.Widget Tick(int size = 20)
    {
        var b = H(0, "tick");
        b.SetSizeRequest(size, size);
        b.SetHalign(Gtk.Align.End); b.SetValign(Gtk.Align.Start);
        var i = Icon("object-select-symbolic", Math.Max(8, size - 8));
        i.SetHexpand(true); i.SetHalign(Gtk.Align.Center); i.SetValign(Gtk.Align.Center);
        b.Append(i);
        b.SetTooltipText("Watched");
        return b;
    }

    public static Gtk.Button Pill(string label, string? icon, bool primary, Action click, string css = "minicine-pill")
    {
        var content = H(8);
        if (icon == "info") content.Append(InfoIcon(16));
        else if (icon is not null) content.Append(Icon(icon, 16));
        content.Append(Label(label));
        var b = Gtk.Button.New();
        b.SetChild(content);
        b.AddCssClass(css);
        if (primary) b.AddCssClass("primary");
        b.OnClicked += (_, _) => click();
        return b;
    }

    /// A borderless button that opens a web page.
    public static Gtk.Button LinkButton(Gtk.Widget content, string url, string? tooltip = null, string css = "imdb-link")
    {
        var b = Gtk.Button.New();
        b.SetChild(content);
        b.AddCssClass(css);
        b.SetCursorFromName("pointer");
        if (tooltip is not null) b.SetTooltipText(tooltip);
        b.OnClicked += (_, _) => OpenUrl(url, b);
        return b;
    }

    public static async void OpenUrl(string url, Gtk.Widget from)
    {
        try { await Gtk.UriLauncher.New(url).LaunchAsync(from.GetRoot() as Gtk.Window); }
        catch { /* no browser, or cancelled */ }
    }

    /// Nothing to show: one icon in a circle, a headline, a sentence and the actions, centred (Placeholders.swift EmptyMessage).
    public static Gtk.Box EmptyMessage(string icon, string title, string message, params Gtk.Widget[] actions)
    {
        var box = V(0, "empty-message");
        box.SetHalign(Gtk.Align.Center);
        var circle = H(0, "empty-icon");
        circle.SetSizeRequest(88, 88);
        circle.SetHalign(Gtk.Align.Center);
        var i = Icon(icon, 34);
        i.SetHexpand(true); i.SetHalign(Gtk.Align.Center); i.SetValign(Gtk.Align.Center);
        circle.Append(i);
        circle.SetMarginBottom(22);
        box.Append(circle);
        var t = Wrapped(title, "empty-title");
        t.SetJustify(Gtk.Justification.Center); t.SetXalign(0.5f);
        box.Append(t);
        var m = Wrapped(message, "empty-text");
        m.SetJustify(Gtk.Justification.Center); m.SetXalign(0.5f);
        m.SetMaxWidthChars(52);
        m.SetMarginTop(8);
        box.Append(m);
        if (actions.Length > 0)
        {
            var row = H(12);
            row.SetHalign(Gtk.Align.Center);
            row.SetMarginTop(24);
            foreach (var a in actions) row.Append(a);
            box.Append(row);
        }
        return box;
    }

    public static void Clear(Gtk.Box box)
    {
        while (box.GetFirstChild() is { } c) box.Remove(c);
    }

    public static string Left(Item it) => $"{Util.Duration(Math.Max(0, it.Probe.Duration - it.Resume))} left";
}
