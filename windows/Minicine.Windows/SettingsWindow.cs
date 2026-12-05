using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;
using Minicine;

namespace MinicineWin;

/// Settings: watched folders, TVs for Play on TV, autoplay, remembered track patterns, and which player to use.
sealed class SettingsWindow : Window
{
    readonly Library lib;
    readonly ListBox folders = new() { Height = 150 };
    readonly Button remove;
    readonly TextBlock patterns = Ui.Text("", 13, color: Ui.Dim);
    readonly Button forget;
    readonly TextBlock detected = Ui.Text("", 12, color: Ui.Dim, wrap: true);
    readonly TextBox playerPath = new() { MinWidth = 300 };
    readonly StackPanel tvList = new();
    readonly TextBox tvEntry = new() { MinWidth = 300 };
    readonly Button tvAdd;
    readonly TextBlock tvFooter = Ui.Text("", 12, color: Ui.Dim, wrap: true);
    string tvShown = "";
    readonly StackPanel commandDetails = new();
    readonly TextBlock commandError = Ui.Text("", 12, color: Ui.Warn, wrap: true);
    readonly TextBlock commandResult = Ui.Text("", 12, color: Ui.Dim, wrap: true);
    readonly Button installCommand;

    public SettingsWindow(Library lib)
    {
        this.lib = lib;
        Title = "Minicine Settings";
        Width = 600;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = Ui.Panel;
        Foreground = Ui.White;
        FontFamily = Ui.Font;
        FontSize = 13;
        UseLayoutRounding = true;
        SourceInitialized += (_, _) => Chrome.Apply(this);
        KeyDown += (_, e) => { if (e.Key == Key.Escape) Close(); };

        var root = new StackPanel { Margin = new Thickness(28, 22, 28, 26) };

        root.Children.Add(Header("Folders Minicine watches"));
        folders.SelectionChanged += (_, _) => UpdateButtons();
        root.Children.Add(folders);
        var folderButtons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 0) };
        folderButtons.Children.Add(Ui.Button("Add folder…", null, AddFolder));
        remove = Ui.Button("Remove", null, RemoveFolder);
        remove.Margin = new Thickness(8, 0, 0, 0);
        folderButtons.Children.Add(remove);
        root.Children.Add(folderButtons);

        // TVs (Play on TV): the ones found, the addresses added by hand, and a field to add one.
        root.Children.Add(Header("TVs"));
        root.Children.Add(tvList);
        var tvRow = new DockPanel { Margin = new Thickness(0, 10, 0, 0) };
        var again = Ui.Button("Look Again", null, () => lib.Casting.Search(force: true));
        again.Margin = new Thickness(8, 0, 0, 0);
        tvAdd = Ui.Button("Add", null, AddTv);
        tvAdd.Margin = new Thickness(8, 0, 0, 0);
        DockPanel.SetDock(again, Dock.Right);
        DockPanel.SetDock(tvAdd, Dock.Right);
        tvRow.Children.Add(again);
        tvRow.Children.Add(tvAdd);
        tvEntry.KeyDown += (_, e) => { if (e.Key == Key.Enter) { AddTv(); e.Handled = true; } };
        tvEntry.TextChanged += (_, _) => tvAdd.IsEnabled = tvEntry.Text.Trim().Length > 0;
        System.Windows.Automation.AutomationProperties.SetName(tvEntry, "TV address");
        var entryBox = new Grid();
        entryBox.Children.Add(tvEntry);
        var hint = Ui.Text("TV address, e.g. 192.168.1.20", 13, color: Ui.Dim);
        hint.IsHitTestVisible = false;
        hint.VerticalAlignment = VerticalAlignment.Center;
        hint.Margin = new Thickness(9, 0, 0, 0);
        entryBox.Children.Add(hint);
        tvEntry.TextChanged += (_, _) => hint.Visibility = tvEntry.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        tvRow.Children.Add(entryBox);
        root.Children.Add(tvRow);
        tvFooter.Margin = new Thickness(0, 8, 0, 0);
        root.Children.Add(tvFooter);

        root.Children.Add(Header("Playback"));
        var autoplay = new CheckBox { Content = "Play the next episode automatically", IsChecked = lib.Settings.AutoplayNext };
        autoplay.Click += (_, _) => { lib.Settings.AutoplayNext = autoplay.IsChecked == true; lib.SaveSettings(); };
        root.Children.Add(autoplay);
        var trailers = new CheckBox { Content = "Play trailers in the banner", IsChecked = lib.Settings.BannerTrailers, Margin = new Thickness(0, 10, 0, 0) };
        trailers.Click += (_, _) => { lib.Settings.BannerTrailers = trailers.IsChecked == true; lib.SaveSettings(); };
        root.Children.Add(trailers);
        var patternRow = new DockPanel { Margin = new Thickness(0, 14, 0, 0) };
        forget = Ui.Button("Forget all", null, () => { lib.ForgetTrackRules(); UpdateButtons(); });
        DockPanel.SetDock(forget, Dock.Right);
        patternRow.Children.Add(forget);
        patterns.VerticalAlignment = VerticalAlignment.Center;
        patternRow.Children.Add(patterns);
        root.Children.Add(patternRow);

        root.Children.Add(Header("Player"));
        root.Children.Add(detected);
        var pathRow = new DockPanel { Margin = new Thickness(0, 10, 0, 0) };
        var browse = Ui.Button("Browse…", null, BrowsePlayer);
        browse.Margin = new Thickness(8, 0, 0, 0);
        var clear = Ui.Button("Use default", null, () => SetPlayer(null));
        clear.Margin = new Thickness(8, 0, 0, 0);
        DockPanel.SetDock(clear, Dock.Right);
        DockPanel.SetDock(browse, Dock.Right);
        pathRow.Children.Add(clear);
        pathRow.Children.Add(browse);
        playerPath.Text = lib.Settings.PlayerPath ?? "";
        playerPath.LostKeyboardFocus += (_, _) => SetPlayer(playerPath.Text);
        playerPath.KeyDown += (_, e) => { if (e.Key == Key.Enter) SetPlayer(playerPath.Text); };
        System.Windows.Automation.AutomationProperties.SetName(playerPath, "Player path");
        pathRow.Children.Add(playerPath);
        root.Children.Add(pathRow);

        // Control from other apps: the minicine command, over a private named pipe (off until turned on).
        root.Children.Add(Header("Control from other apps"));
        var allow = new CheckBox { Content = "Allow the minicine command", IsChecked = lib.Settings.ApiEnabled };
        allow.Click += (_, _) => { lib.SetApiEnabled(allow.IsChecked == true); UpdateCommand(); };
        root.Children.Add(allow);
        var about = Ui.Text("Scripts, launchers, voice tools and AI assistants on this computer can play, pause, search and cast with the minicine command. " +
                            "Nothing outside this computer can reach it.", 12, color: Ui.Dim, wrap: true);
        about.Margin = new Thickness(0, 8, 0, 0);
        root.Children.Add(about);
        commandDetails.Margin = new Thickness(0, 10, 0, 0);
        var example = new Border
        {
            Background = Ui.WhiteA(0.06), CornerRadius = new CornerRadius(6), Padding = new Thickness(10, 6, 10, 6), HorizontalAlignment = HorizontalAlignment.Left,
            Child = new TextBox
            {
                Text = "minicine play \"pioneer one\"", IsReadOnly = true, BorderThickness = new Thickness(0), Background = System.Windows.Media.Brushes.Transparent,
                Foreground = Ui.White, FontFamily = new System.Windows.Media.FontFamily("Cascadia Mono, Consolas"), FontSize = 12.5, Padding = new Thickness(0),
            },
        };
        commandDetails.Children.Add(example);
        commandError.Margin = new Thickness(0, 8, 0, 0);
        commandDetails.Children.Add(commandError);
        var commandRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 0) };
        installCommand = Ui.Button("Add minicine to PATH", null, () =>
        {
            commandResult.Text = MinicineCommand.Install();
            commandResult.Visibility = Visibility.Visible;
            UpdateCommand();
        });
        installCommand.Margin = new Thickness(0, 0, 14, 0);
        commandRow.Children.Add(installCommand);
        var reference = Ui.Button("Command reference", "LinkButton", () => Ui.OpenUrl("https://github.com/isaacrowntree/minicine/blob/master/api/README.md"));
        reference.VerticalAlignment = VerticalAlignment.Center;
        commandRow.Children.Add(reference);
        commandDetails.Children.Add(commandRow);
        commandResult.Margin = new Thickness(0, 8, 0, 0);
        commandResult.Visibility = Visibility.Collapsed;
        commandDetails.Children.Add(commandResult);
        root.Children.Add(commandDetails);

        var note = Ui.Text("Anime defaults to Japanese audio with full English subtitles. Change the tracks on any title (or in the player while it plays) " +
                           "and Minicine uses that choice for every file with the same track pattern. Artwork comes from Cinemeta (only titles are looked up). " +
                           $"Minicine keeps its data in {Paths.Data}.", 12, color: Ui.Dim, wrap: true);
        note.Margin = new Thickness(0, 22, 0, 0);
        root.Children.Add(note);

        root.Children.Add(Header("About Minicine"));
        var version = typeof(SettingsWindow).Assembly.GetName().Version?.ToString(3) ?? "1.0";
        var aboutText = new TextBlock { TextWrapping = TextWrapping.Wrap, Foreground = Ui.Dim, FontSize = 12.5, LineHeight = 19 };
        aboutText.Inlines.Add(new System.Windows.Documents.Run($"Minicine {version}, by Isaac Rowntree at ") { Foreground = Ui.White });
        aboutText.Inlines.Add(Link("Zack Design", "https://zackdesign.biz"));
        aboutText.Inlines.Add(new System.Windows.Documents.Run(". MIT licensed. ") { Foreground = Ui.White });
        aboutText.Inlines.Add(Link("Source on GitHub", "https://github.com/isaacrowntree/minicine"));
        aboutText.Inlines.Add(new System.Windows.Documents.Run(" · "));
        aboutText.Inlines.Add(Link("Report a problem", "https://github.com/isaacrowntree/minicine/issues"));
        root.Children.Add(aboutText);

        // Tall content scrolls rather than running off a small screen.
        Content = new ScrollViewer { Content = root, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        MaxHeight = SystemParameters.WorkArea.Height - 40;
        FillFolders();
        UpdateButtons();
        FillTvs();
        UpdateCommand();
        tvAdd.IsEnabled = false;
        lib.Changed += FillTvs;
        lib.Changed += UpdateCommand;
        Closed += (_, _) => { lib.Changed -= FillTvs; lib.Changed -= UpdateCommand; };
        lib.Casting.Search();
    }

    static System.Windows.Documents.Hyperlink Link(string text, string url)
    {
        var h = new System.Windows.Documents.Hyperlink(new System.Windows.Documents.Run(text)) { NavigateUri = new Uri(url), Foreground = Ui.Accent };
        h.RequestNavigate += (_, e) => { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true }); e.Handled = true; };
        return h;
    }

    static TextBlock Header(string s)
    {
        var t = Ui.Text(s, 15, FontWeights.SemiBold);
        t.Margin = new Thickness(0, 18, 0, 10);
        return t;
    }

    void FillFolders()
    {
        folders.Items.Clear();
        foreach (var r in lib.Settings.Roots)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Tag = r };
            row.Children.Add(Ui.Icon(Ui.GFolder, 14, Ui.Accent));
            var label = Ui.Text(r, 13);
            label.Margin = new Thickness(10, 0, 0, 0);
            row.Children.Add(label);
            folders.Items.Add(new ListBoxItem { Content = row, Tag = r, ToolTip = r });
        }
    }

    void UpdateButtons()
    {
        remove.IsEnabled = folders.SelectedItem is not null && lib.Settings.Roots.Count > 1;
        patterns.Text = $"Remembered track patterns: {lib.RememberedPatterns}";
        forget.IsEnabled = lib.RememberedPatterns > 0;
        detected.Text = lib.Player.PlayerPath is { } p
            ? $"Minicine plays videos with {p}."
            : "No player found. Install mpv (winget install mpv) or mpv.net (winget install mpv.net), then restart Minicine, or choose its .exe below.";
    }

    void AddFolder()
    {
        var dlg = new OpenFolderDialog { Title = "Choose folders with videos", Multiselect = true };
        if (dlg.ShowDialog(this) != true) return;
        var roots = lib.Settings.Roots.ToList();
        foreach (var f in dlg.FolderNames)
            if (!roots.Contains(f, StringComparer.OrdinalIgnoreCase)) roots.Add(f);
        lib.SetRoots(roots);
        FillFolders();
        UpdateButtons();
    }

    void RemoveFolder()
    {
        if (folders.SelectedItem is not ListBoxItem { Tag: string r } || lib.Settings.Roots.Count <= 1) return;
        lib.SetRoots(lib.Settings.Roots.Where(x => x != r).ToList());
        FillFolders();
        UpdateButtons();
    }

    void BrowsePlayer()
    {
        var dlg = new OpenFileDialog { Title = "Choose mpv.exe or mpvnet.exe", Filter = "Programs (*.exe)|*.exe" };
        if (dlg.ShowDialog(this) == true) SetPlayer(dlg.FileName);
    }

    void SetPlayer(string? path)
    {
        path = path?.Trim().Trim('"');
        var value = string.IsNullOrEmpty(path) ? null : path;
        if (value is not null && !File.Exists(value)) { detected.Text = $"Can’t find {value}."; return; }
        if (value == lib.Settings.PlayerPath) { UpdateButtons(); return; }
        lib.Settings.PlayerPath = value;
        lib.SaveSettings();
        playerPath.Text = value ?? "";
        UpdateButtons();
    }

    /// Rebuilt on Library.Changed, but only when what it shows changed (it fires every second or two while playing).
    void FillTvs()
    {
        var c = lib.Casting;
        tvFooter.Text = Casting.Go2tv is null
            ? "Play on TV uses go2tv, a free app: download it from https://github.com/alexballas/go2tv/releases/latest and put go2tv.exe in %LOCALAPPDATA%\\Programs\\go2tv."
            : "Play on TV sends videos with go2tv over DLNA. If a TV isn’t found (some VPNs block it), add its address.";
        var sig = $"{c.Searching}|{string.Join(";", c.Devices.Select(d => d.Name + "@" + d.Location))}|{string.Join(";", c.Addresses)}";
        if (sig == tvShown) return;
        tvShown = sig;
        tvList.Children.Clear();
        if (c.Devices.Count == 0)
            tvList.Children.Add(Ui.Text(c.Searching ? "Looking for TVs…" : "No TVs found yet.", 13, color: Ui.Dim));
        foreach (var tv in c.Devices)
        {
            var row = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
            var host = Ui.Text(Uri.TryCreate(tv.Location, UriKind.Absolute, out var u) ? u.Host : "", 13, color: Ui.Dim);
            DockPanel.SetDock(host, Dock.Right);
            row.Children.Add(host);
            row.Children.Add(Labelled("\uE7F4", tv.Name, Ui.White));
            tvList.Children.Add(row);
        }
        foreach (var a in c.Addresses)
        {
            var row = new DockPanel { Margin = new Thickness(0, 3, 0, 3) };
            var rm = Ui.Button(Ui.Icon(Ui.GClose, 10, Ui.Dim), "CircleButton", () => c.RemoveAddress(a), "Forget this address");
            rm.Width = rm.Height = 24;
            System.Windows.Automation.AutomationProperties.SetName(rm, $"Forget {a}");
            DockPanel.SetDock(rm, Dock.Right);
            row.Children.Add(rm);
            row.Children.Add(Labelled("\uE968", a, Ui.Dim));      // network
            tvList.Children.Add(row);
        }
    }

    static StackPanel Labelled(string glyph, string text, System.Windows.Media.Brush color)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        p.Children.Add(Ui.Icon(glyph, 14, Ui.Accent));
        var t = Ui.Text(text, 13, color: color);
        t.Margin = new Thickness(10, 0, 0, 0);
        p.Children.Add(t);
        return p;
    }

    /// The minicine command's details show only while it is allowed.
    void UpdateCommand()
    {
        commandDetails.Visibility = lib.Settings.ApiEnabled ? Visibility.Visible : Visibility.Collapsed;
        commandError.Text = lib.Api.Error ?? "";
        commandError.Visibility = lib.Api.Error is null ? Visibility.Collapsed : Visibility.Visible;
        installCommand.Visibility = MinicineCommand.Installed ? Visibility.Collapsed : Visibility.Visible;
    }

    void AddTv()
    {
        var a = tvEntry.Text.Trim();
        if (a.Length == 0 || lib.Casting.Addresses.Contains(a)) return;
        lib.Casting.AddAddress(a);
        tvEntry.Text = "";
    }
}
