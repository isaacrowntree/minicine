namespace Minicine.Linux;

static class Shortcuts
{
    static readonly (string Group, (string Accel, string Title)[] Items)[] All =
    [
        ("Browsing", [("Left Right Up Down", "Move between cards"), ("Return", "Play"), ("space", "Details"), ("Menu", "Card menu"),
                      ("slash", "Search"), ("<Control>f", "Search"), ("Escape", "Back / clear search")]),
        ("General", [("<Control>r", "Rescan folders"), ("<Control>comma", "Preferences"), ("<Control>question", "Keyboard shortcuts"), ("<Control>q", "Quit")]),
    ];

    public static void Show(Gtk.Window parent)
    {
        var groups = string.Join("", All.Select(g =>
            $"<child><object class=\"GtkShortcutsGroup\"><property name=\"title\">{g.Group}</property>" +
            string.Join("", g.Items.Select(i =>
                $"<child><object class=\"GtkShortcutsShortcut\"><property name=\"accelerator\">{System.Security.SecurityElement.Escape(i.Accel)}</property>" +
                $"<property name=\"title\">{i.Title}</property></object></child>")) +
            "</object></child>"));
        var xml = "<interface><object class=\"GtkShortcutsWindow\" id=\"w\"><property name=\"modal\">1</property>" +
                  $"<child><object class=\"GtkShortcutsSection\"><property name=\"section-name\">main</property>{groups}</object></child></object></interface>";
        var b = Gtk.Builder.NewFromString(xml, -1);
        if (b.GetObject("w") is Gtk.Window w) { w.SetTransientFor(parent); w.Present(); }
    }
}
