using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using Minicine;
using Shapes = System.Windows.Shapes;

namespace MinicineWin;

/// While the first scan runs, and when there is nothing to show. Mirrors macos/Sources/Minicine/Placeholders.swift.
static class Placeholders
{
    /// The home page's own shape (banner, rows of cards) in soft placeholders that pulse, like the Apple TV app.
    /// Real cards then appear in the same places, so nothing jumps. No spinner, no "Loading…".
    public static FrameworkElement SkeletonHome(double width, double heroHeight, double pad, double cardW, double gap)
    {
        var cards = Math.Max(1, (int)((width - pad) / (cardW + gap)) + 1);
        var root = new StackPanel { Width = width, ClipToBounds = true, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Left };
        System.Windows.Automation.AutomationProperties.SetName(root, "Loading your library");

        // Banner: a dim wash with the title, overview and buttons where the real ones go.
        var banner = new Grid { Height = heroHeight, Background = Ui.Gradient(new Point(0, 0), new Point(0, 1), (Ui.PanelColor, 0), (Ui.BgColor, 1)) };
        var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(pad, 0, pad, 100) };
        lines.Children.Add(Block(Math.Min(420, width * 0.32), 46, 8, 0));
        lines.Children.Add(Block(Math.Min(300, width * 0.24), 13, 4, 14));
        lines.Children.Add(Block(Math.Min(520, width * 0.4), 12, 4, 14));
        lines.Children.Add(Block(Math.Min(460, width * 0.35), 12, 4, 8));
        var pills = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 20, 0, 0) };
        pills.Children.Add(Block(112, 38, 19, 0));
        var second = Block(112, 38, 19, 0);
        second.Margin = new Thickness(12, 0, 0, 0);
        pills.Children.Add(second);
        lines.Children.Add(pills);
        banner.Children.Add(lines);
        root.Children.Add(banner);

        var rows = new StackPanel { Margin = new Thickness(0, -60, 0, 0) };
        double[] headers = [170, 130, 150];
        double[] widths = [0.6, 0.45, 0.7, 0.5];
        for (var r = 0; r < 3; r++)
        {
            var row = new StackPanel { Margin = new Thickness(0, 0, 0, 22) };
            var head = Block(headers[r], 17, 4, 0);
            head.Margin = new Thickness(pad, 0, 0, 0);
            row.Children.Add(head);
            var strip = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(pad, 12, 0, 12) };
            for (var c = 0; c < cards; c++)
            {
                var card = new StackPanel { Margin = new Thickness(0, 0, gap, 0) };
                card.Children.Add(new Border { Width = cardW, Height = Math.Round(cardW * 9 / 16), CornerRadius = new CornerRadius(8), Background = Ui.WhiteA(0.055) });
                card.Children.Add(Block(cardW * widths[(r + c) % 4], 10, 4, 6));
                // A slow wave across each row rather than everything blinking at once.
                Pulse(card, c * 0.12 + r * 0.2);
                strip.Children.Add(card);
            }
            row.Children.Add(strip);
            rows.Children.Add(row);
        }
        root.Children.Add(rows);
        return root;
    }

    static Border Block(double width, double height, double radius, double top) => new()
    {
        Width = width, Height = height, CornerRadius = new CornerRadius(radius), Background = Ui.WhiteA(0.07),
        HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, top, 0, 0),
    };

    static void Pulse(UIElement e, double delay)
    {
        e.Opacity = 0.45;
        if (!SystemParameters.ClientAreaAnimation) return;      // "Show animations in Windows" is off
        e.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.45, 1, TimeSpan.FromSeconds(1.1))
        {
            BeginTime = TimeSpan.FromSeconds(delay), AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut },
        });
    }

    /// Nothing to show: an icon in a circle, a headline, a sentence and the buttons, centred.
    public static FrameworkElement EmptyMessage(string glyph, string title, string message, params Button[] actions)
    {
        var p = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
        var circle = new Grid { Width = 88, Height = 88, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 22) };
        circle.Children.Add(new Shapes.Ellipse { Fill = new SolidColorBrush(Ui.WithAlpha(Ui.AccentColor, 0.1)), Stroke = new SolidColorBrush(Ui.WithAlpha(Ui.AccentColor, 0.18)), StrokeThickness = 1 });
        var icon = Ui.Icon(glyph, 34, Ui.Accent);
        icon.HorizontalAlignment = HorizontalAlignment.Center;
        circle.Children.Add(icon);
        p.Children.Add(circle);
        var head = Ui.Text(title, 24, FontWeights.Bold, wrap: true);
        head.FontFamily = Ui.DisplayFont;
        head.TextAlignment = TextAlignment.Center;
        head.MaxWidth = 560;
        head.HorizontalAlignment = HorizontalAlignment.Center;
        p.Children.Add(head);
        var text = Ui.Text(message, 14, color: Ui.Dim, wrap: true);
        text.TextAlignment = TextAlignment.Center;
        text.LineHeight = 21;
        text.MaxWidth = 420;
        text.HorizontalAlignment = HorizontalAlignment.Center;
        text.Margin = new Thickness(0, 8, 0, 0);
        p.Children.Add(text);
        if (actions.Length > 0)
        {
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 24, 0, 0) };
            for (var i = 0; i < actions.Length; i++)
            {
                if (i > 0) actions[i].Margin = new Thickness(12, 0, 0, 0);
                buttons.Children.Add(actions[i]);
            }
            p.Children.Add(buttons);
        }
        p.Opacity = 0;
        p.Loaded += (_, _) => Ui.Fade(p, 1, 300);
        return p;
    }
}

/// A backdrop from a popular film or show behind the empty screens (Backdrop.Shared), darkened so the words on it stay
/// readable, with where it's from (a link to the title on IMDb) at the bottom right. Mirrors Backdrop.swift's BackdropView.
sealed class BackdropView : Grid
{
    readonly Image image = new() { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly Button from;
    readonly TextBlock fromText = Ui.Text("", 11, color: Ui.WhiteA(0.5));

    public BackdropView()
    {
        ClipToBounds = true;
        Children.Add(image);
        Children.Add(new Border { Background = Ui.BlackA(0.45), IsHitTestVisible = false });
        // Darker in the middle, behind the words and buttons; darker at the top and bottom too.
        var radial = new RadialGradientBrush { RadiusX = 0.6, RadiusY = 0.7 };
        radial.GradientStops.Add(new GradientStop(Ui.WithAlpha(Ui.BgColor, 0.78), 0));
        radial.GradientStops.Add(new GradientStop(Ui.WithAlpha(Ui.BgColor, 0.35), 1));
        radial.Freeze();
        Children.Add(new Border { Background = radial, IsHitTestVisible = false });
        Children.Add(new Border
        {
            IsHitTestVisible = false,
            Background = Ui.Gradient(new Point(0, 0), new Point(0, 1), (Ui.WithAlpha(Ui.BgColor, 0.75), 0), (Ui.WithAlpha(Ui.BgColor, 0), 0.5), (Ui.WithAlpha(Ui.BgColor, 0.9), 1)),
        });
        from = Ui.Button(fromText, "PlainLink", () => { if (Backdrop.Shared.Current is { } p) Ui.OpenUrl(p.Url); }, "Open on IMDb");
        from.HorizontalAlignment = HorizontalAlignment.Right;
        from.VerticalAlignment = VerticalAlignment.Bottom;
        from.Margin = new Thickness(16);
        from.Focusable = false;
        Children.Add(from);
        Show(fade: false);
        Loaded += (_, _) =>
        {
            Backdrop.Shared.Changed -= OnChanged;
            Backdrop.Shared.Changed += OnChanged;
            _ = Backdrop.Shared.RefreshAsync();
        };
        Unloaded += (_, _) => Backdrop.Shared.Changed -= OnChanged;
    }

    void OnChanged() => Show(fade: true);

    void Show(bool fade)
    {
        var p = Backdrop.Shared.Current;
        if (p is null || !File.Exists(p.Path)) { image.Source = null; from.Visibility = Visibility.Collapsed; return; }
        Images.Show(image, "backdrop:" + p.Path, () => Task.FromResult<string?>(p.Path), 1920, fade);
        fromText.Text = $"From {p.Title}";
        from.Visibility = p.Title.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }
}
