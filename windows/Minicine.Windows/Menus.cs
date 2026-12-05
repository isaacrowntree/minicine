using System.Windows;
using System.Windows.Controls;
using Minicine;

namespace MinicineWin;

/// Right-click menus (also the "…" menu on the details panel). Built when they open, so they always reflect current state.
static class Menus
{
    public static MenuItem Entry(string header, Action action, bool danger = false)
    {
        var m = new MenuItem { Header = header };
        if (danger) m.Foreground = (System.Windows.Media.Brush)Application.Current.FindResource("DangerBrush");
        m.Click += (_, e) => { e.Handled = true; action(); };
        return m;
    }

    /// Attaches a menu that is rebuilt each time it opens (right-click, Shift+F10, the Menu key).
    public static void Attach(FrameworkElement target, Action<ContextMenu> fill)
    {
        var menu = new ContextMenu();
        target.ContextMenu = menu;
        target.ContextMenuOpening += (_, _) => { menu.Items.Clear(); fill(menu); };
    }

    /// Opens a menu under a button (the "…" button).
    public static void Popup(FrameworkElement anchor, Action<ContextMenu> fill)
    {
        var menu = new ContextMenu { PlacementTarget = anchor, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        fill(menu);
        anchor.ContextMenu = menu;      // so callers can tell it is open (ContextMenu.IsOpen)
        menu.IsOpen = true;
    }

    public static void FillTitle(ContextMenu m, Title t, MainWindow host, bool withInfo)
    {
        var lib = host.Lib;
        m.Items.Add(Entry(t.PlayLabel, () => lib.Play(t.Item)));
        if (t.Item.InProgress) m.Items.Add(Entry("Play from the start", () => lib.Play(t.Item, fromStart: true)));
        if (withInfo) m.Items.Add(Entry("More info", () => host.OpenDetails(t)));
        m.Items.Add(new Separator());
        if (t.Type == TitleType.Show)
        {
            var all = t.Episodes.All(e => e.Watched);
            m.Items.Add(Entry(all ? "Mark show as unwatched" : "Mark show as watched", () => lib.SetWatched(t.Episodes, !all)));
        }
        else m.Items.Add(Entry(t.Item.Watched ? "Mark as unwatched" : "Mark as watched", () => lib.SetWatched([t.Item], !t.Item.Watched)));
        m.Items.Add(PlayOnTV(t.Item, lib));
        m.Items.Add(Entry("Show in Explorer", () => lib.Reveal(t.Item)));
        m.Items.Add(new Separator());
        m.Items.Add(Entry(t.Type == TitleType.Show ? "Move show to Recycle Bin…" : "Move to Recycle Bin…", () => host.ConfirmTrash(t), danger: true));
    }

    public static void FillEpisode(ContextMenu m, Item e, Library lib)
    {
        m.Items.Add(Entry("Play", () => lib.Play(e)));
        if (e.InProgress) m.Items.Add(Entry("Play from the start", () => lib.Play(e, fromStart: true)));
        m.Items.Add(Entry(e.Watched ? "Mark as unwatched" : "Mark as watched", () => lib.SetWatched([e], !e.Watched)));
        m.Items.Add(PlayOnTV(e, lib));
        m.Items.Add(new Separator());
        m.Items.Add(Entry("Show in Explorer", () => lib.Reveal(e)));
    }

    /// "Play on TV ▸": the TVs found (click one to play this item there), stop, search again, add one by address.
    public static MenuItem PlayOnTV(Item item, Library lib)
    {
        var m = new MenuItem { Header = "Play on TV" };
        FillPlayOnTV(m.Items, item, lib);
        return m;
    }

    /// The TVs and Play on TV actions, into a submenu or a menu of their own (the TV button on an episode row).
    public static void FillPlayOnTV(ItemCollection items, Item item, Library lib)
    {
        var c = lib.Casting;
        c.Search();      // refresh the list if the last look was a while ago
        if (c.Devices.Count == 0) items.Add(new MenuItem { Header = c.Searching ? "Looking for TVs…" : "No TVs found", IsEnabled = false });
        foreach (var tv in c.Devices) items.Add(Entry(tv.Name, () => CastTo(item, tv, lib)));
        items.Add(new Separator());
        if (c.Current is { } s) items.Add(Entry($"Stop Playing on {s.Tv.Name}", c.Stop));
        items.Add(Entry("Look for TVs Again", () => c.Search(force: true)));
        items.Add(Entry("Add a TV by Address…", () => (Application.Current.MainWindow as MainWindow)?.OpenSettings()));
    }

    static void CastTo(Item item, TVDevice tv, Library lib)
    {
        if (Casting.Go2tv is null)
        {
            MessageBox.Show(Application.Current.MainWindow,
                "Play on TV uses go2tv, a free app that sends videos to TVs over DLNA.\n\n" +
                "Download go2tv for Windows from https://github.com/alexballas/go2tv/releases/latest, unzip it, and put go2tv.exe " +
                "in %LOCALAPPDATA%\\Programs\\go2tv, then try again. (A folder on your PATH works too, after restarting Minicine.)",
                "Play on TV needs go2tv", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        lib.Casting.Cast(item, tv);
    }
}
