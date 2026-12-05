namespace Minicine.Linux;

/// Right-click / "…" menus. Items point at window actions ("win.play" etc.) that take a title or item id.
static class Menus
{
    static Gio.MenuItem Item(string label, string action, string id)
    {
        var i = Gio.MenuItem.New(label, null);
        i.SetActionAndTargetValue(action, GLib.Variant.NewString(id));
        return i;
    }

    public static Gio.Menu ForTitle(Library lib, Title t, bool withInfo)
    {
        var menu = Gio.Menu.New();
        var play = Gio.Menu.New();
        play.AppendItem(Item(t.PlayLabel, "win.play", t.Id));
        if (t.Item.InProgress) play.AppendItem(Item("Play from the Start", "win.play-start", t.Id));
        if (withInfo) play.AppendItem(Item("More Info", "win.info", t.Id));
        menu.AppendSection(null, play);
        var mark = Gio.Menu.New();
        mark.AppendItem(Item(t.Type == TitleType.Show
            ? (t.AllWatched ? "Mark Show as Unwatched" : "Mark Show as Watched")
            : (t.Item.Watched ? "Mark as Unwatched" : "Mark as Watched"), "win.toggle-watched", t.Id));
        mark.AppendSubmenu("Play on TV", PlayOnTV(lib, t.Item));
        mark.AppendItem(Item("Show in Files", "win.reveal", t.Id));
        menu.AppendSection(null, mark);
        var trash = Gio.Menu.New();
        trash.AppendItem(Item(t.Type == TitleType.Show ? "Move Show to Trash…" : "Move to Trash…", "win.trash", t.Id));
        menu.AppendSection(null, trash);
        return menu;
    }

    public static Gio.Menu ForEpisode(Library lib, Item e)
    {
        var menu = Gio.Menu.New();
        var play = Gio.Menu.New();
        play.AppendItem(Item("Play", "win.ep-play", e.Id));
        if (e.InProgress) play.AppendItem(Item("Play from the Start", "win.ep-play-start", e.Id));
        menu.AppendSection(null, play);
        var more = Gio.Menu.New();
        more.AppendItem(Item(e.Watched ? "Mark as Unwatched" : "Mark as Watched", "win.ep-watched", e.Id));
        more.AppendSubmenu("Play on TV", PlayOnTV(lib, e));
        more.AppendItem(Item("Show in Files", "win.ep-reveal", e.Id));
        menu.AppendSection(null, more);
        return menu;
    }

    /// "Play on TV ▸": the TVs found (picking one plays this item there), stop, search again, add one by address.
    /// The TV is passed as "<item id>\u001f<TV location>" to win.cast.
    public static Gio.Menu PlayOnTV(Library lib, Item item)
    {
        var c = lib.Casting;
        c.Search();      // refresh the list if the last look was a while ago
        var menu = Gio.Menu.New();
        var tvs = Gio.Menu.New();
        if (c.Devices.Count == 0) tvs.AppendItem(Gio.MenuItem.New(c.Searching ? "Looking for TVs…" : "No TVs found", null));
        foreach (var tv in c.Devices) tvs.AppendItem(Item(tv.Name, "win.cast", item.Id + "\u001f" + tv.Id));
        menu.AppendSection(null, tvs);
        var more = Gio.Menu.New();
        if (c.Current is { } s) more.Append($"Stop Playing on {s.Tv.Name}", "win.cast-stop");
        more.Append("Look for TVs Again", "win.cast-search");
        more.Append("Add a TV by Address…", "app.preferences");
        menu.AppendSection(null, more);
        return menu;
    }

    /// Shows a context menu at (x, y) in the widget's coordinates.
    public static void Popup(Gtk.Widget parent, Gio.MenuModel model, double x, double y)
    {
        var pm = Gtk.PopoverMenu.NewFromModel(model);
        pm.SetParent(parent);
        pm.SetHasArrow(false);
        pm.SetHalign(Gtk.Align.Start);
        var r = new Gdk.Rectangle { X = (int)x, Y = (int)y, Width = 1, Height = 1 };
        pm.SetPointingTo(r);
        pm.OnClosed += (_, _) => GLib.Functions.IdleAdd(0, () => { pm.Unparent(); return false; });
        pm.Popup();
    }
}
