namespace Minicine.Linux;

/// Floating remote for whatever mpv is playing: frame, title, seek bar, −10 / play-pause / +10 / next / stop.
sealed class NowPlaying
{
    public readonly Gtk.Revealer Root;
    readonly MainWindow mw;
    readonly Art art;
    readonly Gtk.Label title, time;
    readonly Gtk.Scale scale;
    readonly Gtk.Image ppIcon;
    readonly Gtk.Button pp, next;
    DateTime userSeek = DateTime.MinValue;

    Player P => mw.Lib.Player;

    public NowPlaying(MainWindow mw)
    {
        this.mw = mw;
        Root = Gtk.Revealer.New();
        Root.SetTransitionType(Gtk.RevealerTransitionType.SlideUp);
        Root.SetTransitionDuration(200);

        var bar = Ui.H(16, "np");
        bar.SetHalign(Gtk.Align.Center);
        art = new Art(96, 54, 256, "np-art");
        art.Root.SetValign(Gtk.Align.Center);
        bar.Append(art.Root);

        var mid = Ui.V(4);
        mid.SetSizeRequest(360, -1);
        mid.SetValign(Gtk.Align.Center);
        var top = Ui.H();
        top.Append(Ui.Label("NOW PLAYING", "np-label"));
        top.Append(Ui.Spacer());
        time = Ui.Label("", "np-time");
        top.Append(time);
        mid.Append(top);
        title = Ui.Ellipsized("", "np-title");
        title.SetMaxWidthChars(40);
        mid.Append(title);
        scale = Gtk.Scale.NewWithRange(Gtk.Orientation.Horizontal, 0, 1, 1);
        scale.SetDrawValue(false);
        scale.AddCssClass("np-scale");
        scale.OnChangeValue += (_, a) =>
        {
            userSeek = DateTime.UtcNow;
            P.SeekTo(Math.Max(0, a.Value));
            time.SetText($"{Util.Clock(a.Value)} / {Util.Clock(P.Duration)}");
            return false;
        };
        mid.Append(scale);
        bar.Append(mid);

        var buttons = Ui.H(6);
        buttons.SetValign(Gtk.Align.Center);
        buttons.Append(Button("media-seek-backward-symbolic", "Back 10 seconds", () => P.Seek(-10)));
        ppIcon = Ui.Icon("media-playback-pause-symbolic", 18);
        pp = Gtk.Button.New(); pp.SetChild(ppIcon); pp.AddCssClass("remote"); pp.AddCssClass("big");
        pp.OnClicked += (_, _) => P.TogglePause();
        buttons.Append(pp);
        buttons.Append(Button("media-seek-forward-symbolic", "Forward 10 seconds", () => P.Seek(10)));
        next = Button("media-skip-forward-symbolic", "Next episode", () => P.PlayNext());
        buttons.Append(next);
        var sep = Gtk.Separator.New(Gtk.Orientation.Vertical);
        sep.SetMarginStart(4); sep.SetMarginEnd(4); sep.SetMarginTop(8); sep.SetMarginBottom(8);
        buttons.Append(sep);
        buttons.Append(Button("media-playback-stop-symbolic", "Stop and close player", () => P.Stop()));
        bar.Append(buttons);

        var wrap = Ui.H(0, "np-wrap");
        wrap.Append(bar);
        bar.SetHexpand(true);
        Root.SetChild(wrap);
    }

    static Gtk.Button Button(string icon, string tip, Action act)
    {
        var b = Gtk.Button.New();
        b.SetChild(Ui.Icon(icon, 14));
        b.AddCssClass("remote");
        b.SetTooltipText(tip);
        b.OnClicked += (_, _) => act();
        return b;
    }

    public void Refresh()
    {
        var active = P.IsActive;
        if (Root.GetRevealChild() != active) Root.SetRevealChild(active);
        if (P.Current is not { } it) return;
        art.Load(Images.ArtFor(it, null, true));
        title.SetText(it.Kind == Kind.Episode ? $"{it.Title} · {it.EpLabel}" : it.Title);
        var dur = Math.Max(1, P.Duration > 0 ? P.Duration : it.Probe.Duration);
        if ((DateTime.UtcNow - userSeek).TotalSeconds > 1.5)
        {
            scale.SetRange(0, dur);
            scale.SetValue(Math.Min(P.Position, dur));
            time.SetText($"{Util.Clock(P.Position)} / {Util.Clock(P.Duration)}");
        }
        ppIcon.SetFromIconName(P.Paused ? "media-playback-start-symbolic" : "media-playback-pause-symbolic");
        pp.SetTooltipText(P.Paused ? "Play" : "Pause");
        next.SetVisible(it.Kind == Kind.Episode && mw.Lib.EpisodeAfter(it) is not null);
    }
}
