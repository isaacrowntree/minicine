namespace Minicine.Linux;

/// A title's own page, pushed onto the navigation view: backdrop + logo + Play, then overview, tracks and facts,
/// and the episode list for shows. Rebuilt in place when anything it shows changes.
sealed class DetailPage
{
    public readonly Adw.NavigationPage Page;
    public readonly string TitleId;
    readonly MainWindow mw;
    readonly Gtk.ScrolledWindow scroll;
    readonly Gtk.Box content;
    string sig = "", castSig = "";
    Gtk.MenuButton? more;
    Gtk.Widget? playButton;
    readonly List<Gtk.Widget> episodeRows = [];
    // The trailer / recap playing over the artwork (with sound). Kept across rebuilds: moved to the new hero.
    Gtk.Overlay? heroOverlay;
    Gtk.Overlay? videoLayer;
    TrailerView? video;
    int build;

    Library Lib => mw.Lib;

    public DetailPage(MainWindow mw, Title t)
    {
        this.mw = mw;
        TitleId = t.Id;
        content = Ui.V();
        scroll = Gtk.ScrolledWindow.New();
        scroll.SetPolicy(Gtk.PolicyType.Never, Gtk.PolicyType.Automatic);
        scroll.SetChild(content);
        scroll.SetVexpand(true);

        var header = Adw.HeaderBar.New();
        header.AddCssClass("detail-header");
        header.SetShowTitle(false);
        var view = Adw.ToolbarView.New();
        view.AddTopBar(header);
        view.SetExtendContentToTopEdge(true);
        view.SetTopBarStyle(Adw.ToolbarStyle.Flat);
        view.SetContent(scroll);
        view.AddCssClass("detail");

        Page = Adw.NavigationPage.New(view, t.DisplayTitle);
        Page.SetTag("detail");
        Page.OnHidden += (_, _) => CloseVideo();
        Refresh();
    }

    public void FocusDefault()
    {
        var t = Lib.Titles.FirstOrDefault(x => x.Id == TitleId);
        if (t?.Type == TitleType.Show && t.Episodes.FindIndex(e => e.Id == t.Item.Id) is var i and >= 0 && i < episodeRows.Count && i > 0)
            episodeRows[i].GrabFocus();
        else playButton?.GrabFocus();
    }

    static string CastSignature(Library lib)
    {
        var c = lib.Casting;
        return $"{c.Searching}|{c.Current?.Tv.Name}|{string.Join(";", c.Devices.Select(d => d.Id))}";
    }

    static string Signature(Library lib, Title t, int w, int h)
    {
        var c = lib.TrackChoiceFor(t.Item);
        var eps = string.Join(",", t.Episodes.Select(e => $"{e.Id}{(e.Watched ? "w" : "")}{(int)(e.Progress * 100)}"));
        return $"{w}x{h}|{t.Item.Id}|{t.Meta?.Name}|{t.Meta?.Backdrop}|{t.Meta?.Logo}|{t.Meta?.Episodes?.Count}|{t.Meta?.Trailers?.Count}|{t.Meta?.Rating}|{t.Item.Watched}|{(int)(t.Item.Progress * 100)}|{t.Played}|" +
               $"{c.Source}|{c.Audio?.N}|{c.Sub?.N}|{c.SubOff}|{lib.PatternCount(t.Item)}|{eps}";
    }

    public void Refresh()
    {
        var t = Lib.Titles.FirstOrDefault(x => x.Id == TitleId);
        if (t is null) { mw.CloseDetail(this); return; }
        var (w, h) = mw.Size;
        var s = Signature(Lib, t, w, h);
        // The "…" menu holds Play on TV: keep its TV list current (not while it is open).
        var cs = CastSignature(Lib);
        if (cs != castSig && more is { } m && !m.GetActive()) { castSig = cs; m.SetMenuModel(Menus.ForTitle(Lib, t, false)); }
        if (s == sig) return;
        var first = sig.Length == 0;
        sig = s;
        Page.SetTitle(t.DisplayTitle);

        // Keep the scroll position and the focused episode across rebuilds.
        var y = scroll.GetVadjustment()!.GetValue();
        var focusedEp = episodeRows.FindIndex(r => r.HasFocus);
        var playFocused = playButton?.HasFocus == true;
        // The video over the artwork carries on in the new hero.
        if (videoLayer is not null) heroOverlay?.RemoveOverlay(videoLayer);
        Ui.Clear(content);
        episodeRows.Clear();
        build++;
        Build(t, w, h);
        if (videoLayer is not null) heroOverlay?.AddOverlay(videoLayer);
        if (!first)
        {
            GLib.Functions.IdleAdd(0, () => { scroll.GetVadjustment()!.SetValue(y); return false; });
            if (focusedEp >= 0 && focusedEp < episodeRows.Count) episodeRows[focusedEp].GrabFocus();
            else if (playFocused) playButton?.GrabFocus();
        }
    }

    void Build(Title t, int w, int h)
    {
        var it = t.Item;
        content.Append(BuildHero(t, it, (int)Math.Min(h * 0.58, w * 0.42)));

        var body = Ui.V(30);
        body.SetMarginStart(40); body.SetMarginEnd(40); body.SetMarginTop(4); body.SetMarginBottom(60);
        var cols = Ui.H(48);
        var left = Ui.V(14);
        left.SetHexpand(true);
        left.Append(Ui.MetaLine(t, true));
        if (t.Meta?.Overview is { Length: > 0 } o) left.Append(Ui.Wrapped(o, "overview"));
        if (it.InProgress)
        {
            var line = Ui.H(12);
            var bar = Ui.Progress(it.Progress, "minicine-progress round");
            bar.SetSizeRequest(160, -1); bar.SetValign(Gtk.Align.Center);
            line.Append(bar);
            line.Append(Ui.Label($"{Util.Clock(it.Resume)} of {Util.Clock(it.Probe.Duration)} · {Ui.Left(it)}", "resume-line"));
            left.Append(line);
        }
        if (it.AudioTracks.Count > 1 || it.SubTracks.Count > 0)
        {
            var tp = TrackPanel(it);
            tp.SetMarginTop(8);
            left.Append(tp);
        }
        cols.Append(left);
        var facts = Facts(t, it);
        facts.SetSizeRequest(FactsWidth, -1);
        cols.Append(facts);
        body.Append(cols);
        if (t.Type == TitleType.Show) body.Append(Recaps(t.DisplayTitle, it.Season ?? 1));
        if (t.Type == TitleType.Show) body.Append(Episodes(t));

        var clamp = Adw.Clamp.New();
        clamp.SetMaximumSize(1180);
        clamp.SetTighteningThreshold(1000);
        clamp.SetChild(body);
        // The artwork's colour washes down from under the banner (see AmbientWash).
        var wash = Ui.V(0, "detail-wash");
        wash.Append(clamp);
        content.Append(wash);
    }

    // Artwork, logo, and the two things you came here to do.
    Gtk.Widget BuildHero(Title t, Item it, int height)
    {
        var ov = Gtk.Overlay.New();
        ov.SetOverflow(Gtk.Overflow.Hidden);
        var sizer = Ui.V(); sizer.SetSizeRequest(-1, height); sizer.SetHexpand(true);
        ov.SetChild(sizer);
        var art = new Art(1, 1, 1920, "detail-art");
        art.Root.SetHexpand(true); art.Root.SetVexpand(true);
        var artSource = Images.ArtFor(it, t.Meta);
        art.Load(artSource);
        ov.AddOverlay(art.Root);
        _ = AmbientWash.SetAsync(artSource);
        foreach (var g in new[] { "detail-grad-v", "detail-grad-h" }) { var b = Ui.H(0, g); b.SetCanTarget(false); ov.AddOverlay(b); }

        var col = Ui.V(16);
        col.SetHalign(Gtk.Align.Start);
        col.SetMarginStart(40); col.SetMarginBottom(22);
        var logo = new Logo(400, 120, "detail-title");
        logo.Update(t);
        col.Append(logo.Root);
        if (t.Type == TitleType.Show) col.Append(Ui.Ellipsized(EpisodeHeadline(t, it), "episode-headline"));

        var buttons = Ui.H(10);
        var play = Ui.Pill(t.PlayLabel, "media-playback-start-symbolic", true, () => Lib.Play(it));
        playButton = play;
        buttons.Append(play);
        if (it.InProgress) buttons.Append(Ui.Pill("From the start", "edit-undo-symbolic", false, () => Lib.Play(it, true)));
        if (t.Meta?.Trailers is { Count: > 0 } && Trailers.Available)
            buttons.Append(Ui.Pill("Trailer", "media-playback-start-symbolic", false, PlayTrailer));
        more = Gtk.MenuButton.New();
        more.SetIconName("view-more-horizontal-symbolic");
        more.AddCssClass("round-more");
        more.SetTooltipText("More");
        more.SetMenuModel(Menus.ForTitle(Lib, t, false));
        castSig = CastSignature(Lib);
        more.SetValign(Gtk.Align.Center);
        buttons.Append(more);
        col.Append(buttons);

        var clamp = Adw.Clamp.New();
        clamp.SetMaximumSize(1180);
        clamp.SetTighteningThreshold(1000);
        clamp.SetValign(Gtk.Align.End);
        clamp.SetChild(col);
        ov.AddOverlay(clamp);
        heroOverlay = ov;
        return ov;
    }

    // ---------- trailer / recap over the artwork ----------

    /// The title's own trailer (the "Trailer" button).
    public void PlayTrailer()
    {
        if (Lib.Titles.FirstOrDefault(x => x.Id == TitleId)?.Meta?.Trailers is { Count: > 0 } tr) PlayVideo(tr[0]);
    }

    /// Plays a YouTube video with sound and YouTube's controls over the artwork, until it ends or is closed.
    void PlayVideo(string id)
    {
        if (!Trailers.Available) { Ui.OpenUrl($"https://www.youtube.com/watch?v={id}", content); return; }
        if (video?.VideoId == id) return;
        CloseVideo();
        var layer = Gtk.Overlay.New();
        layer.AddCssClass("video-layer");
        var black = Ui.V(0, "video-stage"); black.SetHexpand(true); black.SetVexpand(true);
        layer.SetChild(black);
        // Starts muted (it always starts, even where sound can't play yet), then turns the sound on once it plays.
        var v = new TrailerView(id, true, false);
        var unmuted = false;
        v.Widget.AddCssClass("video-web");
        layer.AddOverlay(v.Widget);
        v.State += s =>
        {
            if (s == "playing") { v.Widget.AddCssClass("shown"); if (!unmuted) { unmuted = true; v.SetMuted(false); } }
            if (s == "ended" || s.StartsWith("error")) CloseVideo();
        };
        // Full width on a black stage; the top of the stage fades into the page, so letterbox bars baked into a
        // trailer disappear into it.
        var fade = Ui.V(0, "video-fade");
        fade.SetCanTarget(false);
        layer.AddOverlay(fade);
        var close = Gtk.Button.New();
        var cc = Ui.H(6); cc.Append(Ui.Icon("window-close-symbolic", 14)); cc.Append(Ui.Label("Close"));
        close.SetChild(cc);
        close.AddCssClass("glass-pill");
        close.SetHalign(Gtk.Align.End); close.SetValign(Gtk.Align.Start);
        close.SetMarginTop(58); close.SetMarginEnd(16);   // below the header bar's window buttons
        close.OnClicked += (_, _) => CloseVideo();
        layer.AddOverlay(close);
        videoLayer = layer; video = v;
        heroOverlay?.AddOverlay(layer);
        GLib.Functions.IdleAdd(0, () => { scroll.GetVadjustment()!.SetValue(0); return false; });
    }

    void CloseVideo()
    {
        video?.Stop();
        if (videoLayer is not null && videoLayer.GetParent() is Gtk.Overlay o) o.RemoveOverlay(videoLayer);
        video = null; videoLayer = null;
    }

    // ---------- recaps & trailers (YouTube, through yt-dlp) ----------

    /// Recaps of the season before the one you're up to, and trailers for the one you're on (Videos.swift RecapsSection).
    Gtk.Widget Recaps(string show, int season)
    {
        var box = Ui.V(14);
        var head = Ui.H(12);
        head.Append(Ui.Label(season > 1 ? "Recaps & trailers" : "Trailers", "episodes-title"));
        var sub = Ui.Label("from YouTube · choose one to watch", "dim small");
        sub.SetValign(Gtk.Align.Baseline);
        head.Append(sub);
        box.Append(head);
        if (!VideoSearch.Available)
        {
            box.Append(Ui.Wrapped("Install yt-dlp to find recaps and trailers: sudo apt install yt-dlp", "dim small"));
            return box;
        }
        var b = build;
        foreach (var (label, query) in VideoSearch.QueriesFor(show, season))
        {
            var sec = Ui.V(8);
            sec.Append(Ui.Label(label.ToUpperInvariant(), "recap-label"));
            var slot = Ui.V();
            sec.Append(slot);
            var task = VideoSearch.SearchAsync(query);
            if (task.IsCompleted) FillRecaps(slot, task.Result);
            else
            {
                var wait = Ui.H(8);
                var sp = Gtk.Spinner.New(); sp.SetSpinning(true);
                wait.Append(sp); wait.Append(Ui.Label("Searching…", "dim small"));
                slot.Append(wait);
                _ = Fill();
                async Task Fill()
                {
                    IReadOnlyList<WebVideo> list;
                    try { list = await task; } catch { list = []; }
                    if (b != build) return;   // rebuilt meanwhile (that build has its own)
                    Ui.Clear(slot);
                    FillRecaps(slot, list);
                }
            }
            box.Append(sec);
        }
        return box;
    }

    void FillRecaps(Gtk.Box slot, IReadOnlyList<WebVideo> list)
    {
        if (list.Count == 0) { slot.Append(Ui.Label("Nothing found.", "dim small")); return; }
        var line = Ui.H(12);
        line.SetMarginTop(4); line.SetMarginBottom(4);
        line.SetHalign(Gtk.Align.Start);
        foreach (var v in list) line.Append(VideoCard(v));
        var sc = Gtk.ScrolledWindow.New();
        sc.SetPolicy(Gtk.PolicyType.External, Gtk.PolicyType.Never);
        sc.SetPropagateNaturalHeight(true);
        sc.SetChild(line);
        sc.AddCssClass("strip");
        slot.Append(sc);
    }

    static readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(15) };
    static readonly string ThumbDir = Path.Combine(Path.GetTempPath(), "minicine-youtube");

    Gtk.Widget VideoCard(WebVideo v)
    {
        var card = Ui.V(6, "video-card");
        card.SetFocusable(true);
        card.SetSizeRequest(220, -1);
        card.SetValign(Gtk.Align.Start);
        var art = new Art(220, 124, 440, "card-art");
        art.Load("yt:" + v.Id, async () =>
        {
            var f = Path.Combine(ThumbDir, v.Id + ".jpg");
            if (File.Exists(f)) return f;
            try
            {
                var data = await http.GetByteArrayAsync(v.Thumbnail);
                Directory.CreateDirectory(ThumbDir);
                await File.WriteAllBytesAsync(f, data);
                return f;
            }
            catch { return null; }
        });
        var playIcon = Ui.H(0, "ep-play");
        playIcon.SetHalign(Gtk.Align.Center); playIcon.SetValign(Gtk.Align.Center);
        playIcon.SetSizeRequest(44, 44);
        var pi = Ui.Icon("media-playback-start-symbolic", 18); pi.SetHexpand(true);
        playIcon.Append(pi);
        playIcon.SetCanTarget(false);
        art.Add(playIcon);
        card.Append(art.Root);
        var title = Ui.Wrapped(v.Title, "video-title", 2);
        title.SetMaxWidthChars(1); title.SetHexpand(false);
        title.SetSizeRequest(220, -1);
        card.Append(title);
        card.Append(Ui.Ellipsized(v.Channel + (v.DurationText is { } dt ? $" · {dt}" : ""), "card-sub"));
        card.SetTooltipText(v.Title);
        var click = Gtk.GestureClick.New();
        click.SetButton(1);
        click.OnReleased += (_, a) => { if (a.NPress == 1) PlayVideo(v.Id); };
        card.AddController(click);
        var keys = Gtk.EventControllerKey.New();
        keys.OnKeyPressed += (_, a) => { if (a.Keyval is Keys.Return or Keys.KpEnter or Keys.Space) { PlayVideo(v.Id); return true; } return false; };
        card.AddController(keys);
        return card;
    }

    static string EpisodeHeadline(Title t, Item it)
    {
        var name = t.Meta?.EpisodeFor(it.Season, it.Episode)?.Name;
        var lead = it.InProgress ? "Continue" : t.Played is not null ? "Up next" : "Start with";
        return $"{lead}  ·  {it.EpLabel}" + (name is { Length: > 0 } ? $"  ·  {name}" : "");
    }

    // ---------- audio / subtitles ----------

    Gtk.Widget TrackPanel(Item item)
    {
        var c = Lib.TrackChoiceFor(item);
        var audio = c.Audio ?? item.AudioTracks.FirstOrDefault(t => t.IsDefault) ?? item.AudioTracks.FirstOrDefault();
        var sub = c.SubOff ? null : (c.Sub ?? (c.Source == TrackSource.FileDefault ? item.SubTracks.FirstOrDefault(t => t.IsDefault) : null));
        var box = Ui.V(10);
        var pickers = Ui.H(10);
        pickers.Append(Picker("Audio", "audio-volume-high-symbolic", item.AudioTracks, audio, false,
            t => Lib.SetTrackRule(item, t, sub, sub is null && c.SubOff)));
        pickers.Append(Picker("Subtitles", "media-view-subtitles-symbolic", item.SubTracks, sub, true,
            t => Lib.SetTrackRule(item, audio, t, t is null)));
        box.Append(pickers);

        var unsure = c.Source == TrackSource.Unsure;
        var status = Ui.H(6, unsure ? "track-status warn" : "track-status");
        status.Append(Ui.Icon(c.Source switch
        {
            TrackSource.Pattern or TrackSource.Show => "emblem-ok-symbolic",
            TrackSource.Auto => "starred-symbolic",
            TrackSource.Unsure => "dialog-warning-symbolic",
            _ => "text-x-generic-symbolic",
        }, 14, "status-icon"));
        var text = Ui.Wrapped(c.Status(Lib.PatternCount(item)));
        status.Append(text);
        if (c.Source is TrackSource.Pattern or TrackSource.Show)
        {
            var reset = Gtk.Button.NewWithLabel("Reset");
            reset.AddCssClass("link-button-minicine");
            reset.OnClicked += (_, _) => Lib.ClearTrackRule(item);
            status.Append(reset);
        }
        status.SetTooltipText("Changing audio or subtitles here (or in mpv while it plays) sets them for every file with the same set of tracks.");
        box.Append(status);
        return box;
    }

    static Gtk.Widget Picker(string name, string icon, IReadOnlyList<Track> tracks, Track? selected, bool allowOff, Action<Track?> choose)
    {
        var label = Ui.H(7);
        label.Append(Ui.Icon(icon, 14, "dim"));
        label.Append(Ui.Label(name, "dim"));
        var value = Ui.Ellipsized(selected?.ShortName(tracks) ?? "Off", "track-value");
        value.SetMaxWidthChars(24);
        label.Append(value);
        label.Append(Ui.Icon("pan-down-symbolic", 12, "dim"));

        var btn = Gtk.MenuButton.New();
        btn.SetChild(label);
        btn.AddCssClass("track-btn");
        btn.SetTooltipText(name);
        btn.SetSensitive(tracks.Count > 0);

        var pop = Gtk.Popover.New();
        pop.AddCssClass("track-pop");
        var list = Ui.V(2);
        void Add(string text, bool on, Track? t)
        {
            var row = Ui.H(8);
            var check = Ui.Icon("object-select-symbolic", 14);
            check.SetOpacity(on ? 1 : 0);
            row.Append(check);
            row.Append(Ui.Label(text));
            var b = Gtk.Button.New();
            b.SetChild(row);
            b.AddCssClass("flat"); b.AddCssClass("track-item");
            b.OnClicked += (_, _) => { pop.Popdown(); choose(t); };
            list.Append(b);
        }
        if (allowOff)
        {
            Add("Off", selected is null, null);
            list.Append(Gtk.Separator.New(Gtk.Orientation.Horizontal));
        }
        foreach (var t in tracks) Add($"{t.N}. {t.Label}", t.N == selected?.N, t);
        pop.SetChild(list);
        btn.SetPopover(pop);
        return btn;
    }

    // ---------- facts ----------

    const int FactsWidth = 270;

    Gtk.Box Facts(Title t, Item it)
    {
        var box = Ui.V(11);
        void Fact(string label, string value, string? link = null, Action? act = null)
        {
            var f = Ui.V(2);
            f.Append(Ui.Label(label, "fact-label"));
            f.Append(Ui.Wrapped(value, "fact-value"));
            if (link is not null && act is not null)
            {
                var b = Gtk.Button.NewWithLabel(link);
                b.AddCssClass("link-button-minicine");
                b.SetHalign(Gtk.Align.Start);
                b.OnClicked += (_, _) => act();
                f.Append(b);
            }
            box.Append(f);
        }
        if (t.Meta?.Cast is { Count: > 0 } cast) box.Append(PersonNames.Fact("Cast", [.. cast.Take(3)], FactsWidth));
        if (t.Meta?.Director is { Count: > 0 } dir) box.Append(PersonNames.Fact("Director", [.. dir.Take(2)], FactsWidth));
        if (t.Meta?.Writer is { Count: > 0 } wr) box.Append(PersonNames.Fact(wr.Count == 1 ? "Writer" : "Writers", [.. wr.Take(2)], FactsWidth));
        if (t.Meta?.Genres is { Count: > 0 } g) Fact("Genres", string.Join(", ", g.Take(3)));
        if (t.Type == TitleType.Show && t.Meta?.Status is { Length: > 0 } st)
            Fact("Status", st == "Continuing" ? "Still airing" + (t.Meta.Year is { } y ? $" · since {y}" : "") : st);
        else if (t.Meta?.ReleasedText is { } rel) Fact("Released", rel);
        if (t.Meta?.Country is { Length: > 0 } country) Fact("Country", country);
        if (t.Meta?.Awards is { Length: > 0 } awards) Fact("Awards", awards);
        Fact("Video", it.VideoLine);
        if (it.AudioTracks.Count == 1 && it.SubTracks.Count == 0 && it.AudioTracks[0] is var a)
            Fact("Audio", $"{a.Language} {(a.Channels >= 8 ? "7.1" : a.Channels >= 6 ? "5.1" : "stereo")}");
        if (t.Type == TitleType.Show)
        {
            var w = t.Episodes.Count(e => e.Watched);
            Fact("In your library", Ui.Plural(t.Episodes.Count, "episode") + (w > 0 ? $" · {w} watched" : ""));
        }
        else
            Fact("File", $"{Path.GetExtension(it.Path).TrimStart('.').ToUpperInvariant()} · {Util.Bytes(it.Size)}", "Show in Files", () => Lib.Reveal(it));
        return box;
    }

    // ---------- episodes ----------

    Gtk.Widget Episodes(Title t)
    {
        var seasons = t.Episodes.Select(e => e.Season ?? 1).Distinct().ToList();
        var summary = seasons.Count > 1 ? $"{seasons.Count} seasons · {t.Episodes.Count} episodes"
            : $"{(seasons.FirstOrDefault(1) == 0 ? "Specials" : $"Season {seasons.FirstOrDefault(1)}")} · {Ui.Plural(t.Episodes.Count, "episode")}";
        var box = Ui.V(12);
        var head = Ui.H(12);
        head.Append(Ui.Label("Episodes", "episodes-title"));
        var sl = Ui.Label(summary, "dim small");
        sl.SetValign(Gtk.Align.Baseline);
        head.Append(sl);
        box.Append(head);
        var list = Ui.V(6);
        foreach (var e in t.Episodes) list.Append(EpisodeRow(e, t.Meta?.EpisodeFor(e.Season, e.Episode)));
        box.Append(list);
        return box;
    }

    Gtk.Widget EpisodeRow(Item e, EpisodeMeta? m)
    {
        var row = Ui.H(18, "episode");
        row.SetFocusable(true);
        var num = Ui.Label($"{e.Episode ?? 0}", "ep-num", 0.5f);
        num.SetSizeRequest(34, -1);
        row.Append(num);

        var art = new Art(200, 112, 400, "ep-art");
        art.Load(Images.StillFor(e, m));
        var playIcon = Ui.H(0, "ep-play");
        playIcon.SetHalign(Gtk.Align.Center); playIcon.SetValign(Gtk.Align.Center);
        playIcon.SetSizeRequest(44, 44);
        var pi = Ui.Icon("media-playback-start-symbolic", 18); pi.SetHexpand(true);
        playIcon.Append(pi);
        playIcon.SetCanTarget(false);
        art.Add(playIcon);
        if (e.InProgress)
        {
            var p = Ui.Progress(e.Progress);
            p.SetValign(Gtk.Align.End);
            art.Add(p);
        }
        art.Root.SetValign(Gtk.Align.Center);
        row.Append(art.Root);

        var text = Ui.V(5);
        text.SetHexpand(true); text.SetValign(Gtk.Align.Center);
        var top = Ui.H(8);
        var name = Ui.Ellipsized(m?.Name is { Length: > 0 } n ? n : $"Episode {e.Episode ?? 0}", "ep-name");
        top.Append(name);
        if (e.Watched) top.Append(Ui.Tick(16));
        top.Append(Ui.Spacer());
        top.Append(Ui.Label(e.InProgress ? Ui.Left(e) : Util.Duration(e.Probe.Duration), "ep-time"));
        top.Append(CastButton(e));
        text.Append(top);
        if (m?.AiredText is { } aired || m?.Rating is > 0)
        {
            var info = Ui.H(10, "ep-info");
            if (m?.AiredText is { } a) info.Append(Ui.Label(a));
            if (m?.Rating is > 0 and var r) info.Append(Ui.Label($"★ {r:0.0}"));
            text.Append(info);
        }
        if (m?.Overview is { Length: > 0 } o) text.Append(Ui.Wrapped(o, "ep-overview", 3));
        row.Append(text);

        var click = Gtk.GestureClick.New();
        click.SetButton(1);
        click.OnReleased += (_, a) => { if (a.NPress == 1) { row.GrabFocus(); Lib.Play(e); } };
        row.AddController(click);
        var rclick = Gtk.GestureClick.New();
        rclick.SetButton(3);
        rclick.OnPressed += (_, a) => { row.GrabFocus(); Menus.Popup(row, Menus.ForEpisode(Lib, Current(e)), a.X, a.Y); };
        row.AddController(rclick);
        var keys = Gtk.EventControllerKey.New();
        keys.OnKeyPressed += (_, a) =>
        {
            if (a.Keyval is Keys.Return or Keys.KpEnter or Keys.Space) { Lib.Play(e); return true; }
            if (a.Keyval == Keys.Menu || (a.Keyval == Keys.F10 && a.State.HasFlag(Gdk.ModifierType.ShiftMask)))
            { Menus.Popup(row, Menus.ForEpisode(Lib, Current(e)), 120, 60); return true; }
            return false;
        };
        row.AddController(keys);
        episodeRows.Add(row);
        return row;
    }

    Item Current(Item e) => Lib.Items.FirstOrDefault(i => i.Id == e.Id) ?? e;

    /// Play on TV for one episode: the TVs found, built when it's opened so the list is current.
    Gtk.Widget CastButton(Item e)
    {
        var b = Gtk.MenuButton.New();
        b.SetIconName("video-display-symbolic");
        b.AddCssClass("ep-cast");
        b.SetTooltipText("Play on TV");
        b.SetValign(Gtk.Align.Center);
        b.SetFocusOnClick(false);
        b.SetCreatePopupFunc(mb => mb.SetMenuModel(Menus.PlayOnTV(Lib, Current(e))));
        return b;
    }
}
