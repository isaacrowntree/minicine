namespace Minicine.Linux;

/// Shown while something plays on a TV: which TV, the title, what the TV says it's doing (every second), the note
/// (e.g. pick the audio with the TV remote), and back 10 / pause-play / forward 30 / stop.
sealed class CastingBar
{
    public readonly Gtk.Revealer Root;
    readonly MainWindow mw;
    readonly Gtk.Label tv, title, status, note;
    readonly Gtk.Image ppIcon;
    readonly Gtk.Button back, pp, forward;
    uint timer;

    Casting C => mw.Lib.Casting;

    public CastingBar(MainWindow mw)
    {
        this.mw = mw;
        Root = Gtk.Revealer.New();
        Root.SetTransitionType(Gtk.RevealerTransitionType.SlideUp);
        Root.SetTransitionDuration(200);

        var bar = Ui.H(14, "np");
        bar.SetHalign(Gtk.Align.Center);
        var icon = Ui.Icon("video-display-symbolic", 20, "cast-icon");
        icon.SetValign(Gtk.Align.Center);
        bar.Append(icon);

        var mid = Ui.V(2);
        mid.SetSizeRequest(380, -1);
        mid.SetValign(Gtk.Align.Center);
        tv = Ui.Ellipsized("", "np-label");
        mid.Append(tv);
        title = Ui.Ellipsized("", "np-title");
        title.SetMaxWidthChars(40);
        mid.Append(title);
        status = Ui.Wrapped("", "np-time", 2);
        status.SetMaxWidthChars(52);
        mid.Append(status);
        note = Ui.Wrapped("", "np-time", 2);
        note.SetMaxWidthChars(52);
        mid.Append(note);
        bar.Append(mid);

        var buttons = Ui.H(6);
        buttons.SetValign(Gtk.Align.Center);
        back = Button("media-seek-backward-symbolic", "Back 10 seconds", () => C.Skip(forward: false));
        buttons.Append(back);
        ppIcon = Ui.Icon("media-playback-pause-symbolic", 18);
        pp = Gtk.Button.New(); pp.SetChild(ppIcon); pp.AddCssClass("remote"); pp.AddCssClass("big");
        pp.OnClicked += (_, _) => C.TogglePause();
        buttons.Append(pp);
        forward = Button("media-seek-forward-symbolic", "Forward 30 seconds", () => C.Skip(forward: true));
        buttons.Append(forward);
        buttons.Append(Button("media-playback-stop-symbolic", "Stop playing on the TV", () => C.Stop()));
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

    /// Called on Library.Changed; the status line also ticks every second (the "waiting for the TV" text changes with time).
    public void Refresh()
    {
        var active = C.Current is not null;
        if (Root.GetRevealChild() != active) Root.SetRevealChild(active);
        if (C.Current is not { } s)
        {
            if (timer != 0) { GLib.Functions.SourceRemove(timer); timer = 0; }
            return;
        }
        tv.SetText("ON " + s.Tv.Name.ToUpperInvariant());
        title.SetText(s.Title);
        status.SetText(C.StatusLine());
        note.SetText(s.Note ?? "");
        note.SetVisible(s.Note is not null);
        back.SetVisible(C.CanSkip);
        forward.SetVisible(C.CanSkip);
        pp.SetVisible(C.Started);
        var paused = C.Status?.State == "PAUSED_PLAYBACK";
        ppIcon.SetFromIconName(paused ? "media-playback-start-symbolic" : "media-playback-pause-symbolic");
        pp.SetTooltipText(paused ? "Play" : "Pause");
        if (timer == 0)
            timer = GLib.Functions.TimeoutAdd(0, 1000, () =>
            {
                if (C.Current is null) { timer = 0; return false; }
                status.SetText(C.StatusLine());
                return true;
            });
    }
}
