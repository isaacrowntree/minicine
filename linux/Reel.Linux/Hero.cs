namespace Reel.Linux;

/// Title logo (or a big title when there's no logo), sized to fit a box and anchored bottom-left.
sealed class Logo
{
    public readonly Gtk.Box Root;
    readonly Art art;
    readonly Gtk.Label text;
    readonly int maxW, maxH;
    string? path;

    public Logo(int maxW, int maxH, string textCss)
    {
        this.maxW = maxW; this.maxH = maxH;
        Root = Ui.V(0);
        Root.SetHalign(Gtk.Align.Start);
        art = new Art(1, 1, 0, "logo", Gtk.ContentFit.Contain);
        art.Root.SetHalign(Gtk.Align.Start);
        art.Root.SetVisible(false);
        text = Ui.Wrapped("", textCss, 2);
        text.SetMaxWidthChars(22);
        art.Loaded += tex =>
        {
            double w = tex.GetWidth(), h = tex.GetHeight();
            var s = Math.Min(maxW / w, maxH / h);
            art.SetSize((int)(w * s), (int)(h * s));
            art.Root.SetVisible(true);
            text.SetVisible(false);
        };
        Root.Append(art.Root);
        Root.Append(text);
    }

    public void Update(Title t)
    {
        text.SetText(t.DisplayTitle);
        var p = t.Meta?.LogoPath is { } l && File.Exists(l) ? l : null;
        if (p == path) return;
        path = p;
        if (p is null) { art.Root.SetVisible(false); text.SetVisible(true); art.Load(null, () => Task.FromResult<string?>(null)); return; }
        art.Load("file:" + p, () => Task.FromResult<string?>(p));
    }
}

/// The home banner: backdrop, gradients, logo, meta line, overview, Play/Resume and More info.
sealed class Hero
{
    public readonly Gtk.Overlay Root;
    public readonly Gtk.Button PlayButton;
    readonly Gtk.Box sizer;
    readonly Gtk.Picture pic;
    readonly Logo logo;
    readonly Gtk.Box metaSlot;
    readonly Gtk.Label overview;
    readonly Gtk.Button more;
    readonly Gtk.Label playText;
    readonly MainWindow mw;
    public string Id { get; private set; } = "";
    string? artKey;

    public Hero(MainWindow mw, Title t, int height, int pad)
    {
        this.mw = mw;
        Root = Gtk.Overlay.New();
        Root.SetOverflow(Gtk.Overflow.Hidden);
        Root.AddCssClass("hero");
        sizer = Ui.V(); sizer.SetSizeRequest(-1, height); sizer.SetHexpand(true);
        Root.SetChild(sizer);
        pic = Gtk.Picture.New();
        pic.SetContentFit(Gtk.ContentFit.Cover); pic.SetCanShrink(true); pic.AddCssClass("art-pic"); pic.SetCanTarget(false);
        Root.AddOverlay(pic);
        foreach (var g in new[] { "hero-grad-h", "hero-grad-v" }) { var b = Ui.H(0, g); b.SetCanTarget(false); Root.AddOverlay(b); }

        var col = Ui.V(14);
        col.SetHalign(Gtk.Align.Start); col.SetValign(Gtk.Align.End);
        col.SetMarginStart(pad); col.SetMarginBottom(100);
        logo = new Logo(440, 150, "hero-title");
        col.Append(logo.Root);
        metaSlot = Ui.H();
        col.Append(metaSlot);
        overview = Ui.Wrapped("", "hero-overview", 3);
        overview.SetMaxWidthChars(68); overview.SetWidthChars(68);
        col.Append(overview);
        var buttons = Ui.H(10);
        buttons.SetMarginTop(6);
        playText = Ui.Label("Play");
        var pc = Ui.H(8); pc.Append(Ui.Icon("media-playback-start-symbolic", 16)); pc.Append(playText);
        PlayButton = Gtk.Button.New(); PlayButton.SetChild(pc); PlayButton.AddCssClass("reel-pill"); PlayButton.AddCssClass("primary");
        PlayButton.OnClicked += (_, _) => { if (Current is { } c) mw.Lib.Play(c.Item); };
        more = Ui.Pill("More info", "info", false, () => { if (Current is { } c) mw.OpenDetail(c); });
        foreach (var b in new[] { PlayButton, more })
        {
            var k = Gtk.EventControllerKey.New();
            k.OnKeyPressed += (_, a) => a.Keyval == Keys.Down && mw.FocusFirstCard();
            b.AddController(k);
        }
        buttons.Append(PlayButton); buttons.Append(more);
        col.Append(buttons);
        Root.AddOverlay(col);
        Update(t);
    }

    Title? Current => mw.Lib.Titles.FirstOrDefault(x => x.Id == Id);

    public void SetHeight(int h) => sizer.SetSizeRequest(-1, h);

    public async void Update(Title t)
    {
        Id = t.Id;
        logo.Update(t);
        Ui.Clear(metaSlot);
        metaSlot.Append(Ui.MetaLine(t));
        overview.SetText(t.Meta?.Overview ?? "");
        overview.SetVisible(t.Meta?.Overview is { Length: > 0 });
        playText.SetText(t.PlayLabel);
        var (key, source) = Images.ArtFor(t.Item, t.Meta);
        if (key == artKey) return;
        artKey = key;
        var path = await source();
        if (artKey != key || path is null) return;
        var tex = await Images.LoadAsync(path, 1920);
        if (artKey != key || tex is null) return;
        pic.SetPaintable(tex);
        pic.AddCssClass("loaded");
    }
}
