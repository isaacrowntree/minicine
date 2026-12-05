namespace Minicine.Linux;

/// Cast and crew names on a title's page. Hovering a name opens a card with the person's photo, what they're known
/// for and a link to IMDb (People.Shared, cached on disk). Opens after a short hover and stays open while the pointer
/// is on the name or the card, so its link can be clicked. Mirrors macos/Sources/Minicine/People.swift.
static class PersonNames
{
    /// "Cast" over "A, B, C", wrapped like text to `width`.
    public static Gtk.Widget Fact(string label, IReadOnlyList<string> names, int width)
    {
        var box = Ui.V(2);
        box.Append(Ui.Label(label, "fact-label"));
        var lines = Ui.V(2);
        Gtk.Box? line = null;
        var used = 0;
        for (var i = 0; i < names.Count; i++)
        {
            var name = Name(names[i]);
            var piece = Ui.H();
            piece.Append(name);
            if (i < names.Count - 1) piece.Append(Ui.Label(", ", "fact-value"));
            piece.Measure(Gtk.Orientation.Horizontal, -1, out _, out var nat, out _, out _);
            if (line is null || used + nat > width) { line = Ui.H(); lines.Append(line); used = 0; }
            line.Append(piece);
            used += nat;
        }
        box.Append(lines);
        return box;
    }

    static Gtk.Widget Name(string name)
    {
        var label = Ui.Label(name, "fact-value person-name");
        var pop = Gtk.Popover.New();
        pop.AddCssClass("person-pop");
        pop.SetAutohide(false);
        pop.SetHasArrow(true);
        pop.SetPosition(Gtk.PositionType.Bottom);
        // Parented only while the name is on screen (a label must have no children left when it's finalized).
        label.OnRealize += (_, _) => { if (pop.GetParent() is null) pop.SetParent(label); };
        label.OnUnrealize += (_, _) => { if (pop.GetParent() is not null) pop.Unparent(); };

        bool overName = false, overCard = false, shown = false;
        uint timer = 0;
        Action? unhook = null;
        void Update()
        {
            var want = overName || overCard;
            if (timer != 0) { GLib.Functions.SourceRemove(timer); timer = 0; }
            if (want == shown) return;
            timer = GLib.Functions.TimeoutAdd(0, want ? 350u : 250u, () =>
            {
                timer = 0;
                var now = overName || overCard;
                if (now == shown) return false;
                shown = now;
                if (now)
                {
                    if (pop.GetParent() is null) return false;
                    pop.SetChild(Card(name));
                    // Fill the card in when IMDb answers.
                    void Changed(Person p) { if (p.Name == name && shown) pop.SetChild(Card(name)); }
                    People.Shared.Changed += Changed;
                    unhook = () => People.Shared.Changed -= Changed;
                    pop.Popup();
                    _ = People.Shared.LoadAsync(name);
                }
                else { pop.Popdown(); unhook?.Invoke(); unhook = null; }
                return false;
            });
        }

        var m = Gtk.EventControllerMotion.New();
        m.OnEnter += (_, _) => { overName = true; label.AddCssClass("hover"); Update(); };
        m.OnLeave += (_, _) => { overName = false; label.RemoveCssClass("hover"); Update(); };
        label.AddController(m);
        var pm = Gtk.EventControllerMotion.New();
        pm.OnEnter += (_, _) => { overCard = true; Update(); };
        pm.OnLeave += (_, _) => { overCard = false; Update(); };
        pop.AddController(pm);
        pop.OnClosed += (_, _) => { shown = false; unhook?.Invoke(); unhook = null; };
        // Warm the cache, so the card usually opens already filled in.
        m.OnEnter += (_, _) => _ = People.Shared.LoadAsync(name);
        return label;
    }

    static Gtk.Widget Card(string name)
    {
        var p = People.Shared.Get(name);
        var row = Ui.H(14, "person-card");
        var photo = new Art(96, 128, 192, "person-photo");
        if (p?.PhotoPath is { } path && File.Exists(path)) photo.Load("file:" + path, () => Task.FromResult<string?>(path));
        else
        {
            Gtk.Widget ph = p is null ? Spinner() : Ui.Icon("avatar-default-symbolic", 34, "dim");
            ph.SetHalign(Gtk.Align.Center); ph.SetValign(Gtk.Align.Center);
            photo.Add(ph);
        }
        photo.Root.SetValign(Gtk.Align.Start);
        row.Append(photo.Root);

        var text = Ui.V(6);
        text.SetSizeRequest(200, -1);
        var n = Ui.Wrapped(name, "person-name-big");
        n.SetMaxWidthChars(24);
        text.Append(n);
        if (p?.KnownFor is { Length: > 0 } k)
        {
            var kl = Ui.Wrapped(k, "person-known");
            kl.SetMaxWidthChars(28);
            text.Append(kl);
        }
        var spacer = Ui.V(); spacer.SetVexpand(true);
        text.Append(spacer);
        if (p?.Url is { } url)
        {
            var c = Ui.H(5);
            c.Append(Ui.Label("IMDb", "imdb-tag"));
            c.Append(Ui.Label("Open on IMDb", "person-link"));
            c.Append(Ui.Label("↗", "imdb-arrow"));
            var b = Ui.LinkButton(c, url);
            b.SetHalign(Gtk.Align.Start);
            text.Append(b);
        }
        else if (p is not null) text.Append(Ui.Label("Not found on IMDb", "person-known"));
        row.Append(text);
        return row;
    }

    static Gtk.Widget Spinner()
    {
        var s = Gtk.Spinner.New();
        s.SetSpinning(true);
        return s;
    }
}
