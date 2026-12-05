namespace Minicine.Linux;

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
    readonly int height;
    // The muted trailer that the banner fades into after a few seconds (Hero.swift).
    readonly Gtk.Button muteButton;
    TrailerView? trailer;
    bool muted = true;
    uint tick;
    long allowedSince;
    readonly HashSet<string> done = [];   // titles whose trailer ended or failed this time round

    public Hero(MainWindow mw, Title t, int height, int pad)
    {
        this.mw = mw;
        this.height = height;
        Root = Gtk.Overlay.New();
        Root.SetOverflow(Gtk.Overflow.Hidden);
        Root.AddCssClass("hero");
        sizer = Ui.V(); sizer.SetSizeRequest(-1, height); sizer.SetHexpand(true);
        Root.SetChild(sizer);
        pic = Gtk.Picture.New();
        pic.SetContentFit(Gtk.ContentFit.Cover); pic.SetCanShrink(true); pic.AddCssClass("art-pic"); pic.SetCanTarget(false);
        Root.AddOverlay(pic);
        trailerSlot = Ui.V(0, "hero-trailer");
        trailerSlot.SetCanTarget(false);
        Root.AddOverlay(trailerSlot);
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
        PlayButton = Gtk.Button.New(); PlayButton.SetChild(pc); PlayButton.AddCssClass("minicine-pill"); PlayButton.AddCssClass("primary");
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

        muteButton = Gtk.Button.New();
        muteButton.SetIconName("audio-volume-muted-symbolic");
        muteButton.AddCssClass("glass-round");
        muteButton.SetTooltipText("Unmute trailer");
        muteButton.SetHalign(Gtk.Align.End); muteButton.SetValign(Gtk.Align.End);
        muteButton.SetMarginEnd(pad); muteButton.SetMarginBottom(100);
        muteButton.SetVisible(false);
        muteButton.SetFocusOnClick(false);
        muteButton.OnClicked += (_, _) =>
        {
            muted = !muted;
            trailer?.SetMuted(muted);
            muteButton.SetIconName(muted ? "audio-volume-muted-symbolic" : "audio-volume-high-symbolic");
            muteButton.SetTooltipText(muted ? "Unmute trailer" : "Mute trailer");
        };
        Root.AddOverlay(muteButton);

        if (Trailers.Available)
        {
            void Start() { if (tick == 0) tick = GLib.Functions.TimeoutAdd(0, 400, () => { Check(); return true; }); }
            Start();
            Root.OnRealize += (_, _) => Start();
            Root.OnUnrealize += (_, _) => Dispose();
        }
        Update(t);
    }

    readonly Gtk.Box trailerSlot;

    /// When the banner may play its trailer: the setting is on, it's on screen near the top, the window is active,
    /// no title's page is open and nothing is playing.
    bool Allowed(Title? t) =>
        mw.Lib.Settings.BannerTrailers && t?.Meta?.Trailers is { Count: > 0 } && !done.Contains(t.Id)
        && Root.GetMapped() && mw.Win.IsActive && !mw.DetailOpen && mw.BannerVisible(height)
        && !mw.Lib.Player.IsActive && mw.Lib.Casting.Current is null;

    void Check()
    {
        var t = Current;
        if (!Allowed(t)) { allowedSince = 0; if (trailer is not null) EndTrailer(false); return; }
        if (trailer is not null) return;
        var now = Environment.TickCount64;
        if (allowedSince == 0) { allowedSince = now; return; }
        if (now - allowedSince < Trailers.BannerDelayMs) return;
        StartTrailer(t!.Meta!.Trailers![0]);
    }

    void StartTrailer(string id)
    {
        var v = new TrailerView(id, true, true);
        muted = true;
        muteButton.SetIconName("audio-volume-muted-symbolic");
        muteButton.SetTooltipText("Unmute trailer");
        trailer = v;
        var forId = Id;
        v.State += s =>
        {
            if (trailer != v) return;
            if (s == "playing")
                // A moment of the player settling before the fade, as on the Mac.
                GLib.Functions.TimeoutAdd(0, 1400, () =>
                {
                    if (trailer == v) { trailerSlot.AddCssClass("shown"); pic.AddCssClass("under-trailer"); muteButton.SetVisible(true); }
                    return false;
                });
            if (s == "ended" || s.StartsWith("error")) { done.Add(forId); EndTrailer(true); }
        };
        trailerSlot.Append(v.Widget);
    }

    /// Back to the artwork: fade out, then drop the web view.
    void EndTrailer(bool fade)
    {
        var v = trailer;
        if (v is null) return;
        trailer = null;
        allowedSince = 0;
        trailerSlot.RemoveCssClass("shown");
        pic.RemoveCssClass("under-trailer");
        muteButton.SetVisible(false);
        v.Pause();
        GLib.Functions.TimeoutAdd(0, fade ? 900u : 10u, () =>
        {
            v.Stop();
            if (v.Widget.GetParent() == trailerSlot) trailerSlot.Remove(v.Widget);
            return false;
        });
    }

    void Dispose()
    {
        if (tick != 0) { GLib.Functions.SourceRemove(tick); tick = 0; }
        if (trailer is { } v) { trailer = null; v.Stop(); }
    }

    Title? Current => mw.Lib.Titles.FirstOrDefault(x => x.Id == Id);

    public void SetHeight(int h) => sizer.SetSizeRequest(-1, h);

    public async void Update(Title t)
    {
        if (t.Id != Id) EndTrailer(false);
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
