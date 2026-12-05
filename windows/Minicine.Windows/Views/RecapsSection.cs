using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Minicine;

namespace MinicineWin;

/// On a show's page: recaps of the season before the one you're up to, and trailers for the one you're on, found on
/// YouTube with yt-dlp. Nothing is chosen automatically; a click plays one. Mirrors Videos.swift's RecapsSection.
sealed class RecapsSection : StackPanel
{
    public string Key { get; }

    public RecapsSection(string show, int season, Action<WebVideo> play)
    {
        Key = $"{show}|{season}";
        Margin = new Thickness(0, 30, 0, 0);
        var head = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 14) };
        head.Children.Add(Ui.Text(season > 1 ? "Recaps & trailers" : "Trailers", 20, FontWeights.SemiBold));
        var sub = Ui.Text("from YouTube · choose one to watch", 13, color: Ui.Dim);
        sub.Margin = new Thickness(12, 0, 0, 2);
        sub.VerticalAlignment = VerticalAlignment.Bottom;
        head.Children.Add(sub);
        Children.Add(head);

        if (!VideoSearch.Available)
        {
            var t = Ui.Text("Install yt-dlp to find recaps and trailers: winget install yt-dlp", 13, color: Ui.Dim, wrap: true);
            t.Margin = new Thickness(0, 0, 0, 10);
            Children.Add(t);
        }
        foreach (var (label, query) in VideoSearch.QueriesFor(show, season))
        {
            var group = new StackPanel { Margin = new Thickness(0, 0, 0, 14) };
            var l = Ui.Text(label.ToUpperInvariant(), 11, FontWeights.Bold, Ui.Dim);
            l.Margin = new Thickness(0, 0, 0, 8);
            group.Children.Add(l);
            var body = new ContentControl { Focusable = false, IsTabStop = false };
            group.Children.Add(body);
            Children.Add(group);
            if (VideoSearch.Available) _ = Fill(body, query, play);
        }
    }

    static async Task Fill(ContentControl body, string query, Action<WebVideo> play)
    {
        var task = VideoSearch.SearchAsync(query);
        if (!task.IsCompleted)
        {
            var wait = new StackPanel { Orientation = Orientation.Horizontal };
            wait.Children.Add(Ui.Text("Searching…", 13, color: Ui.Dim));
            body.Content = wait;
        }
        IReadOnlyList<WebVideo> list;
        try { list = await task; } catch { list = []; }
        if (list.Count == 0) { body.Content = Ui.Text("Nothing found.", 13, color: Ui.Dim); return; }
        var strip = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
        foreach (var v in list) strip.Children.Add(Card(v, play));
        body.Content = new SmoothScrollViewer
        {
            Strip = true, Content = strip, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, PanningMode = PanningMode.HorizontalOnly,
        };
    }

    /// Thumbnail (duration in the corner, play on hover), title, channel · duration.
    static Button Card(WebVideo v, Action<WebVideo> play)
    {
        var p = new StackPanel { Width = 220 };
        var pic = new Grid { Width = 220, Height = 124, Clip = new RectangleGeometry(new Rect(0, 0, 220, 124), 8, 8) };
        pic.Children.Add(new Border { Background = Ui.Panel });
        var img = new Image { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Images.Web(img, v.Thumbnail, 220);
        pic.Children.Add(img);
        if (v.Duration is { } d)
            pic.Children.Add(new Border
            {
                Background = Ui.BlackA(0.75), CornerRadius = new CornerRadius(4), Padding = new Thickness(5, 1, 5, 2), Margin = new Thickness(6),
                HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
                Child = Ui.Text(Util.Clock(d), 11, FontWeights.SemiBold),
            });
        var hover = new Grid { Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        hover.Children.Add(new System.Windows.Shapes.Ellipse { Width = 44, Height = 44, Fill = Ui.BlackA(0.6) });
        var g = Ui.Icon(Ui.GPlay, 16);
        g.HorizontalAlignment = HorizontalAlignment.Center;
        g.Margin = new Thickness(3, 0, 0, 0);
        hover.Children.Add(g);
        pic.Children.Add(hover);
        p.Children.Add(pic);
        var title = Ui.Text(v.Title, 13, FontWeights.Medium, maxLines: 2);
        title.Margin = new Thickness(0, 6, 0, 0);
        p.Children.Add(title);
        var line = v.DurationText is { } dt ? (v.Channel.Length > 0 ? $"{v.Channel} · {dt}" : dt) : v.Channel;
        var ch = Ui.Text(line, 12, color: Ui.Dim);
        ch.Margin = new Thickness(0, 2, 0, 0);
        p.Children.Add(ch);

        var b = Ui.Button(p, "PlainLink", () => play(v), v.Title);
        b.Margin = new Thickness(0, 0, 12, 0);
        b.VerticalAlignment = VerticalAlignment.Top;
        System.Windows.Automation.AutomationProperties.SetName(b, $"Play {v.Title}");
        b.MouseEnter += (_, _) => hover.Visibility = Visibility.Visible;
        b.MouseLeave += (_, _) => hover.Visibility = Visibility.Collapsed;
        b.GotKeyboardFocus += (_, _) => hover.Visibility = Visibility.Visible;
        b.LostKeyboardFocus += (_, _) => hover.Visibility = Visibility.Collapsed;
        return b;
    }
}
