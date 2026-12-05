namespace Minicine.Linux;

/// One 16:9 tile. Hover or keyboard focus shows "Play" and "Details"; a click elsewhere opens details;
/// Enter plays, Space opens details, arrows move between cards (across rows), right-click / Menu opens the menu.
sealed class Card
{
    public readonly Gtk.Box Root;
    public readonly string Id;
    public readonly int Row, Col;
    readonly MainWindow mw;
    readonly Art art;
    readonly Gtk.Label name, left, right, playLabel;
    readonly Gtk.Box badges;
    readonly Gtk.Widget tick;
    readonly Gtk.ProgressBar progress;
    Title title;
    bool hover, focused;

    public Card(MainWindow mw, Title t, int width, int row, int col)
    {
        this.mw = mw; title = t; Id = t.Id; Row = row; Col = col;
        var h = (int)Math.Round(width * 9 / 16.0);
        Root = Ui.V(6, "minicine-card");
        Root.SetFocusable(true);
        Root.SetSizeRequest(width, -1);
        Root.SetHalign(Gtk.Align.Start);
        Root.SetValign(Gtk.Align.Start);

        art = new Art(width, h, 640, "card-art");
        var shade = Ui.H(0, "card-shade"); shade.SetCanTarget(false);
        art.Add(shade);

        name = Ui.Ellipsized("", "card-title");
        name.SetValign(Gtk.Align.End); name.SetHalign(Gtk.Align.Fill); name.SetCanTarget(false);
        art.Add(name);

        badges = Ui.H(5);
        badges.SetHalign(Gtk.Align.Start); badges.SetValign(Gtk.Align.Start);
        badges.SetMarginStart(8); badges.SetMarginTop(8); badges.SetCanTarget(false);
        art.Add(badges);

        tick = Ui.Tick();
        tick.SetMarginEnd(8); tick.SetMarginTop(8); tick.SetCanTarget(false);
        art.Add(tick);

        // Hover / focus actions
        var actions = Ui.H(0, "card-actions");
        var buttons = Ui.H(8);
        buttons.SetHalign(Gtk.Align.Center); buttons.SetValign(Gtk.Align.Center); buttons.SetHexpand(true);
        playLabel = Ui.Label("Play");
        var playContent = Ui.H(6); playContent.Append(Ui.Icon("media-playback-start-symbolic", 12)); playContent.Append(playLabel);
        var play = Gtk.Button.New(); play.SetChild(playContent); play.AddCssClass("card-action"); play.AddCssClass("primary");
        play.SetFocusable(false); play.SetFocusOnClick(false);
        play.OnClicked += (_, _) => { Root.GrabFocus(); mw.Lib.Play(Current.Item); };
        var infoContent = Ui.H(6); infoContent.Append(Ui.InfoIcon(13)); infoContent.Append(Ui.Label("Details"));
        var info = Gtk.Button.New(); info.SetChild(infoContent); info.AddCssClass("card-action");
        info.SetFocusable(false); info.SetFocusOnClick(false);
        info.OnClicked += (_, _) => { Root.GrabFocus(); mw.OpenDetail(Current); };
        buttons.Append(play); buttons.Append(info);
        actions.Append(buttons);
        art.Add(actions);

        progress = Ui.Progress(0);
        progress.SetValign(Gtk.Align.End); progress.SetCanTarget(false);
        art.Add(progress);

        var ring = Ui.H(0, "card-ring"); ring.SetCanTarget(false);
        art.Add(ring);
        Root.Append(art.Root);

        var under = Ui.H(8, "card-sub");
        left = Ui.Ellipsized("", "left"); left.SetHexpand(true);
        right = Ui.Ellipsized("", "right"); right.SetXalign(1);
        under.Append(left); under.Append(right);
        under.SetMarginStart(2); under.SetMarginEnd(2);
        Root.Append(under);

        // Input
        var click = Gtk.GestureClick.New();
        click.SetButton(1);
        click.OnReleased += (g, a) => { if (a.NPress == 1) { Root.GrabFocus(); mw.OpenDetail(Current); } };
        Root.AddController(click);
        var rclick = Gtk.GestureClick.New();
        rclick.SetButton(3);
        rclick.OnPressed += (g, a) => { Root.GrabFocus(); Menus.Popup(Root, Menus.ForTitle(mw.Lib, Current, true), a.X, a.Y); };
        Root.AddController(rclick);
        var motion = Gtk.EventControllerMotion.New();
        motion.OnEnter += (_, _) => { hover = true; UpdateTexts(); };
        motion.OnLeave += (_, _) => { hover = false; UpdateTexts(); };
        Root.AddController(motion);
        var focus = Gtk.EventControllerFocus.New();
        focus.OnEnter += (_, _) => { focused = true; UpdateTexts(); mw.Focused(this); };
        focus.OnLeave += (_, _) => { focused = false; UpdateTexts(); };
        Root.AddController(focus);
        var keys = Gtk.EventControllerKey.New();
        keys.OnKeyPressed += (_, a) => Key(a.Keyval, a.State);
        Root.AddController(keys);

        Update(t);
    }

    Title Current => mw.Lib.Titles.FirstOrDefault(x => x.Id == Id) ?? title;

    bool Key(uint key, Gdk.ModifierType state)
    {
        switch (key)
        {
            case Keys.Return or Keys.KpEnter: mw.Lib.Play(Current.Item); return true;
            case Keys.Space or Keys.I: mw.OpenDetail(Current); return true;
            case Keys.Left: return mw.Move(this, 0, -1);
            case Keys.Right: return mw.Move(this, 0, 1);
            case Keys.Up: return mw.Move(this, -1, 0);
            case Keys.Down: return mw.Move(this, 1, 0);
            case Keys.Menu:
            case Keys.F10 when state.HasFlag(Gdk.ModifierType.ShiftMask):
                Menus.Popup(Root, Menus.ForTitle(mw.Lib, Current, true), Root.GetWidth() / 2.0, Root.GetWidth() * 9 / 32.0);
                return true;
        }
        return false;
    }

    public void Update(Title t)
    {
        title = t;
        var it = t.Item;
        art.Load(Images.ArtFor(it, t.Meta));
        name.SetText(t.DisplayTitle);
        name.SetMarginBottom(it.InProgress ? 11 : 9);
        Ui.Clear(badges);
        if (it.Fancy) badges.Append(Ui.Badges(it, 2, true));
        tick.SetVisible(t.AllWatched);
        progress.SetVisible(it.InProgress);
        progress.SetFraction(it.Progress);
        playLabel.SetText(t.PlayLabel);
        UpdateTexts();
    }

    void UpdateTexts()
    {
        var t = title;
        var active = hover || focused;
        left.SetText(active ? t.DisplayTitle : LeftText(t));
        if (active) left.AddCssClass("active"); else left.RemoveCssClass("active");
        right.SetText(RightText(t));
    }

    static string LeftText(Title t)
    {
        if (t.Type == TitleType.Show)
        {
            var w = t.Episodes.Count(e => e.Watched);
            return Ui.Plural(t.Episodes.Count, "episode") + (w > 0 && w < t.Episodes.Count ? $" · {w} watched" : "");
        }
        return t.DisplayYear?.ToString() ?? "";
    }

    static string RightText(Title t)
    {
        var it = t.Item;
        if (t.Type == TitleType.Show) return it.InProgress ? $"{it.EpLabel} · {Ui.Left(it)}" : t.Played is not null ? it.EpLabel : "";
        return it.InProgress ? Ui.Left(it) : Util.Duration(it.Probe.Duration);
    }
}

static class Keys
{
    public const uint Return = 0xff0d, KpEnter = 0xff8d, Space = 0x20, I = 0x69, Left = 0xff51, Up = 0xff52, Right = 0xff53, Down = 0xff54,
        Escape = 0xff1b, Slash = 0x2f, KpDivide = 0xffaf, Menu = 0xff67, F10 = 0xffc7, Tab = 0xff09;
}
