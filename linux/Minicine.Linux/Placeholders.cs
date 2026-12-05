namespace Minicine.Linux;

/// While the first scan runs: the page's own shape (banner, rows of cards) in soft placeholders that pulse, so real
/// cards then appear in the same places. No spinner. Mirrors SkeletonHome in macos/Sources/Minicine/Placeholders.swift.
static class Skeleton
{
    /// `heroH` 0: no banner (the Movies / Shows / Other videos pages).
    public static Gtk.Widget Build(int width, int heroH, int pad, int cardW, int gap)
    {
        var root = Ui.V(0, "skeleton");
        root.SetOverflow(Gtk.Overflow.Hidden);
        root.SetCanTarget(false);
        var cards = Math.Max(1, (width - pad) / (cardW + gap) + 1);

        if (heroH > 0)
        {
            var banner = Ui.V(14, "sk-banner");
            banner.SetSizeRequest(-1, heroH);
            var col = Ui.V(14);
            col.SetVexpand(true); col.SetValign(Gtk.Align.End);
            col.SetMarginStart(pad); col.SetMarginBottom(100);
            col.Append(Block(Math.Min(420, (int)(width * 0.32)), 46, "r8"));
            col.Append(Block(Math.Min(300, (int)(width * 0.24)), 13));
            var lines = Ui.V(8);
            lines.Append(Block(Math.Min(520, (int)(width * 0.4)), 12));
            lines.Append(Block(Math.Min(460, (int)(width * 0.35)), 12));
            col.Append(lines);
            var buttons = Ui.H(12);
            buttons.SetMarginTop(6);
            buttons.Append(Block(112, 38, "r19"));
            buttons.Append(Block(112, 38, "r19"));
            col.Append(buttons);
            banner.Append(col);
            root.Append(banner);
        }

        var rows = Ui.V();
        rows.SetMarginTop(heroH > 0 ? -60 : 64);
        int[] titleW = [170, 130, 150];
        double[] subW = [0.6, 0.45, 0.7, 0.5];
        for (var r = 0; r < 3; r++)
        {
            var row = Ui.V(8);
            row.SetMarginBottom(22);
            var head = Block(titleW[r], 17);
            head.SetMarginStart(pad);
            row.Append(head);
            var line = Ui.H(gap);
            line.SetMarginStart(pad); line.SetMarginTop(12); line.SetMarginBottom(12);
            for (var c = 0; c < cards; c++)
            {
                // A slow wave across each row rather than everything blinking at once.
                var card = Ui.V(6, $"sk-pulse sk-d{Math.Min(19, c + r * 2)}");
                card.Append(Block(cardW, (int)Math.Round(cardW * 9 / 16.0), "sk-card"));
                card.Append(Block((int)(cardW * subW[(r + c) % 4]), 10));
                line.Append(card);
            }
            // In a scrolled window, so the cards running past the edge never widen the page.
            var clip = Gtk.ScrolledWindow.New();
            clip.SetPolicy(Gtk.PolicyType.External, Gtk.PolicyType.Never);
            clip.SetPropagateNaturalHeight(true);
            clip.SetChild(line);
            row.Append(clip);
            rows.Append(row);
        }
        root.Append(rows);
        return root;
    }

    static Gtk.Box Block(int w, int h, string extra = "")
    {
        var b = Ui.H(0, ("sk-block " + extra).Trim());
        b.SetSizeRequest(w, h);
        b.SetHalign(Gtk.Align.Start);
        return b;
    }
}

/// A popular film's backdrop behind the empty screens (Backdrop.Shared), darkened with scrims so the words stay
/// readable, with "From <title>" (a link to it on IMDb) at the bottom right. A new one is fetched once per launch
/// and swapped in when it arrives. Mirrors BackdropView in macos/Sources/Minicine/Backdrop.swift.
sealed class BackdropView
{
    public readonly Gtk.Overlay Root;
    readonly Gtk.Picture pic;
    readonly Gtk.Box credit;
    string? shown;

    public BackdropView(Gtk.Widget message)
    {
        Root = Gtk.Overlay.New();
        Root.SetVexpand(true); Root.SetHexpand(true);
        Root.SetOverflow(Gtk.Overflow.Hidden);
        Root.AddCssClass("backdrop");
        var sizer = Ui.V(); sizer.SetVexpand(true); sizer.SetHexpand(true);
        Root.SetChild(sizer);
        pic = Gtk.Picture.New();
        pic.SetContentFit(Gtk.ContentFit.Cover); pic.SetCanShrink(true); pic.AddCssClass("art-pic"); pic.SetCanTarget(false);
        Root.AddOverlay(pic);
        foreach (var scrim in new[] { "backdrop-dim", "backdrop-vignette", "backdrop-fade" })
        {
            var b = Ui.V(0, scrim); b.SetCanTarget(false);
            Root.AddOverlay(b);
        }
        message.SetValign(Gtk.Align.Start);
        Root.AddOverlay(message);
        credit = Ui.H();
        credit.SetHalign(Gtk.Align.End); credit.SetValign(Gtk.Align.End);
        credit.SetMarginEnd(16); credit.SetMarginBottom(16);
        Root.AddOverlay(credit);

        Backdrop.Shared.Changed += Show;
        Root.OnUnrealize += (_, _) => Backdrop.Shared.Changed -= Show;
        Root.OnRealize += (_, _) => { Backdrop.Shared.Changed -= Show; Backdrop.Shared.Changed += Show; };
        Show();
        _ = Backdrop.Shared.RefreshAsync();
    }

    async void Show()
    {
        if (Backdrop.Shared.Current is not { } p || p.File == shown) return;
        shown = p.File;
        var tex = await Images.LoadAsync(p.Path, 1920);
        if (tex is null || shown != p.File) return;
        pic.RemoveCssClass("loaded");
        pic.SetPaintable(tex);
        GLib.Functions.IdleAdd(0, () => { pic.AddCssClass("loaded"); return false; });
        Ui.Clear(credit);
        if (p.Title.Length > 0) credit.Append(Ui.LinkButton(Ui.Label($"From {p.Title}"), p.Url, "Open on IMDb", "backdrop-credit"));
    }
}
