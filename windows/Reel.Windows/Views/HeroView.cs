using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Reel;

namespace ReelWin;

/// The big banner at the top of Home: backdrop, logo (or title), meta line, overview, Play/Resume + More info.
sealed class HeroView : Grid
{
    readonly MainWindow host;
    public Title Title { get; private set; }
    readonly Image backdrop = new() { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly StackPanel info = new() { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Left };
    public Button PlayButton { get; private set; } = new();
    string? signature;

    public HeroView(MainWindow host, Title title)
    {
        this.host = host;
        Title = title;
        ClipToBounds = true;
        Children.Add(new Border { Background = Ui.Bg });
        Children.Add(backdrop);
        Children.Add(new Border
        {
            IsHitTestVisible = false,
            Background = Ui.Gradient(new Point(0, 0), new Point(1, 0),
                (Ui.WithAlpha(Ui.BgColor, 0.94), 0), (Ui.WithAlpha(Ui.BgColor, 0.55), 0.38), (Ui.WithAlpha(Ui.BgColor, 0), 0.68)),
        });
        Children.Add(new Border
        {
            IsHitTestVisible = false,
            Background = Ui.Gradient(new Point(0, 1), new Point(0, 0), (Ui.BgColor, 0), (Ui.WithAlpha(Ui.BgColor, 0), 0.45)),
        });
        Children.Add(info);
        Update(title);
    }

    public void Layout(double height, double pad)
    {
        Height = height;
        info.Margin = new Thickness(pad, 0, pad, 100);
        info.MaxWidth = 900;
    }

    public void Update(Title t)
    {
        Title = t;
        var it = t.Item;
        Images.Artwork(backdrop, it, t.Meta, 1920);
        // Rebuild the text block only when what it shows changed (keeps keyboard focus on the buttons steady).
        var sig = $"{t.Id}|{it.Id}|{t.PlayLabel}|{t.DisplayTitle}|{t.Meta?.LogoPath}|{t.Meta?.Overview?.Length}|{t.Meta?.Rating}|{t.Episodes.Count}";
        if (sig == signature) return;
        signature = sig;
        var hadFocus = info.IsKeyboardFocusWithin;
        info.Children.Clear();

        if (t.Meta?.LogoPath is { } logo && System.IO.File.Exists(logo))
        {
            var img = new Image { Stretch = Stretch.Uniform, MaxWidth = 440, MaxHeight = 150, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 14) };
            RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
            Images.Logo(img, logo);
            info.Children.Add(img);
        }
        else
        {
            var name = Ui.Text(t.DisplayTitle, 58, FontWeights.Bold, wrap: true);
            name.FontFamily = Ui.DisplayFont;
            name.MaxWidth = 760;
            name.Margin = new Thickness(0, 0, 0, 10);
            info.Children.Add(name);
        }
        var meta = Ui.MetaLine(t);
        meta.Margin = new Thickness(0, 0, 0, 14);
        info.Children.Add(meta);
        if (t.Meta?.Overview is { Length: > 0 } o)
        {
            var ov = Ui.Text(o, 15, color: Ui.WhiteA(0.85), maxLines: 3);
            ov.MaxWidth = 560;
            ov.HorizontalAlignment = HorizontalAlignment.Left;
            ov.Margin = new Thickness(0, 0, 0, 14);
            info.Children.Add(ov);
        }
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 0) };
        PlayButton = Ui.Pill(t.PlayLabel, Ui.GPlay, true, () => host.Lib.Play(Title.Item));
        var more = Ui.Pill("More info", Ui.GInfo, false, () => host.OpenDetails(Title));
        more.Margin = new Thickness(10, 0, 0, 0);
        buttons.Children.Add(PlayButton);
        buttons.Children.Add(more);
        info.Children.Add(buttons);
        if (hadFocus) PlayButton.Focus();
    }
}
