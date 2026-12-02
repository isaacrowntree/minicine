using System.Windows;
using System.Windows.Controls;
using Reel;

namespace ReelWin;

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
        m.Items.Add(Entry("Show in Explorer", () => lib.Reveal(t.Item)));
        m.Items.Add(new Separator());
        m.Items.Add(Entry(t.Type == TitleType.Show ? "Move show to Recycle Bin…" : "Move to Recycle Bin…", () => host.ConfirmTrash(t), danger: true));
    }

    public static void FillEpisode(ContextMenu m, Item e, Library lib)
    {
        m.Items.Add(Entry("Play", () => lib.Play(e)));
        if (e.InProgress) m.Items.Add(Entry("Play from the start", () => lib.Play(e, fromStart: true)));
        m.Items.Add(Entry(e.Watched ? "Mark as unwatched" : "Mark as watched", () => lib.SetWatched([e], !e.Watched)));
        m.Items.Add(new Separator());
        m.Items.Add(Entry("Show in Explorer", () => lib.Reveal(e)));
    }
}
