using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using Reel;
using Shapes = System.Windows.Shapes;

namespace ReelWin;

/// Palette, icon glyphs, formatting and the small building blocks every view shares (badges, progress, tick, pills).
static class Ui
{
    public static readonly Color BgColor = Color.FromRgb(0x0B, 0x0B, 0x0D);
    public static readonly Color PanelColor = Color.FromRgb(0x16, 0x16, 0x1A);
    public static readonly Color AccentColor = Color.FromRgb(0xE8, 0xB4, 0x4C);

    public static readonly Brush Bg = Freeze(new SolidColorBrush(BgColor));
    public static readonly Brush Panel = Freeze(new SolidColorBrush(PanelColor));
    public static readonly Brush Accent = Freeze(new SolidColorBrush(AccentColor));
    public static readonly Brush Dim = Freeze(new SolidColorBrush(Color.FromRgb(0x9A, 0x9A, 0xA3)));
    public static readonly Brush Warn = Freeze(new SolidColorBrush(Color.FromRgb(0xF5, 0xD5, 0x47)));
    public static readonly Brush White = Brushes.White;
    public static Brush WhiteA(double a) => Freeze(new SolidColorBrush(Color.FromArgb((byte)Math.Round(a * 255), 255, 255, 255)));
    public static Brush BlackA(double a) => Freeze(new SolidColorBrush(Color.FromArgb((byte)Math.Round(a * 255), 0, 0, 0)));
    public static Color WithAlpha(Color c, double a) => Color.FromArgb((byte)Math.Round(a * 255), c.R, c.G, c.B);

    public static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI");
    public static readonly FontFamily DisplayFont = new("Segoe UI Variable Display, Segoe UI");
    public static readonly FontFamily IconFont = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    // Segoe MDL2 Assets / Segoe Fluent Icons code points (same in both fonts).
    public const string GPlay = "", GPause = "", GStop = "", GNext = "", GInfo = "", GMore = "",
        GClose = "", GSettings = "", GSearch = "", GCheck = "", GRestart = "", GLeft = "",
        GRight = "", GVolume = "", GSubs = "", GWarn = "", GAuto = "", GDone = "",
        GWindow = "", GFile = "", GFolder = "";

    public static T Freeze<T>(T f) where T : Freezable { f.Freeze(); return f; }

    // ---------- formatting ----------

    public static string Plural(int n, string word) => $"{n} {word}{(n == 1 ? "" : "s")}";
    public static string Rating(double r) => "★ " + r.ToString("0.0", CultureInfo.InvariantCulture);
    public static string Left(Item it) => $"{Util.Duration(it.Probe.Duration - it.Resume)} left";

    // ---------- text ----------

    public static TextBlock Text(string s, double size = 13, FontWeight? weight = null, Brush? color = null, bool wrap = false, int maxLines = 0)
    {
        var t = new TextBlock { Text = s, FontSize = size, FontWeight = weight ?? FontWeights.Normal, Foreground = color ?? White };
        if (wrap || maxLines > 0) t.TextWrapping = TextWrapping.Wrap;
        else t.TextTrimming = TextTrimming.CharacterEllipsis;
        if (maxLines > 0)
        {
            // WPF has no line limit: cap the height at N lines and trim the rest.
            t.TextTrimming = TextTrimming.WordEllipsis;
            t.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
            t.LineHeight = Math.Round(size * 1.35);
            t.MaxHeight = t.LineHeight * maxLines;
        }
        return t;
    }

    public static TextBlock Icon(string glyph, double size = 14, Brush? color = null) => new()
    {
        Text = glyph, FontFamily = IconFont, FontSize = size, Foreground = color ?? White, VerticalAlignment = VerticalAlignment.Center,
    };

    /// Icon + label, the content of most buttons.
    public static StackPanel IconLabel(string glyph, string label, double iconSize = 13, double gap = 8)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal };
        var i = new TextBlock { Text = glyph, FontFamily = IconFont, FontSize = iconSize, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 1, gap, 0) };
        p.Children.Add(i);
        p.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center });
        return p;
    }

    /// A button with a named style from Theme.xaml (null = the default dark button).
    public static Button Button(object content, string? styleKey, Action onClick, string? tip = null)
    {
        var b = new Button { Content = content };
        if (styleKey is not null) b.SetResourceReference(FrameworkElement.StyleProperty, styleKey);
        b.Click += (_, e) => { e.Handled = true; onClick(); };
        if (tip is not null) b.ToolTip = tip;
        return b;
    }

    public static Button Pill(string label, string glyph, bool primary, Action onClick) =>
        Button(IconLabel(glyph, label, 13), primary ? "PillPrimary" : "PillSecondary", onClick);

    // ---------- pieces ----------

    /// 4K / DOLBY VISION / 10-BIT / 5.1 tags. HDR-ish ones are gold.
    public static StackPanel Badges(Item it, int max = 9, bool solid = false)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var b in it.Badges.Take(max))
        {
            var hdr = b.Contains("HDR") || b.Contains("HLG") || b.Contains("DOLBY");
            p.Children.Add(new Border
            {
                Margin = new Thickness(0, 0, 5, 0),
                Padding = new Thickness(5, 1, 5, 1),
                CornerRadius = new CornerRadius(3),
                BorderThickness = new Thickness(1),
                BorderBrush = hdr ? Accent : WhiteA(0.3),
                Background = solid ? BlackA(0.6) : Brushes.Transparent,
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock { Text = b, FontSize = 10.5, FontWeight = FontWeights.Bold, Foreground = hdr ? Accent : WhiteA(0.9) },
            });
        }
        return p;
    }

    /// Thin gold progress bar on a faint track.
    public static Grid Progress(double value, double height = 3)
    {
        value = Math.Clamp(value, 0, 1);
        var g = new Grid { Height = height, VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(value, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1 - value, GridUnitType.Star) });
        g.Children.Add(new Border { Background = WhiteA(0.22) });
        Grid.SetColumnSpan(g.Children[0], 2);
        var fill = new Border { Background = Accent };
        g.Children.Add(fill);
        return g;
    }

    /// Gold circle with a black check: "watched".
    public static Grid WatchedTick(double size = 20)
    {
        var g = new Grid { Width = size, Height = size, ToolTip = "Watched" };
        g.Children.Add(new Shapes.Ellipse { Fill = Accent, Stroke = BlackA(0.35), StrokeThickness = 1 });
        g.Children.Add(new TextBlock
        {
            Text = GCheck, FontFamily = IconFont, FontSize = size * 0.5, FontWeight = FontWeights.Bold, Foreground = Brushes.Black,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        });
        return g;
    }

    /// "2025  ★ 7.0  1h 54m  [4K] [DOLBY VISION]"
    public static WrapPanel MetaLine(Title t, double size = 13)
    {
        var p = new WrapPanel { Orientation = Orientation.Horizontal };
        void Add(string s) => p.Children.Add(new TextBlock { Text = s, FontSize = size, Foreground = Dim, Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center });
        if (t.DisplayYear is { } y) Add(y.ToString(CultureInfo.InvariantCulture));
        if (t.Meta?.Rating is { } r && r > 0) Add(Rating(r));
        Add(t.Type == TitleType.Show ? Plural(t.Episodes.Count, "episode") : Util.Duration(t.Item.Probe.Duration));
        p.Children.Add(Badges(t.Item));
        return p;
    }

    /// Fades an element's opacity.
    public static void Fade(UIElement e, double to, int ms = 180)
    {
        e.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(to, TimeSpan.FromMilliseconds(ms)) { EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut } });
    }

    public static LinearGradientBrush Gradient(Point start, Point end, params (Color c, double at)[] stops)
    {
        var b = new LinearGradientBrush { StartPoint = start, EndPoint = end };
        foreach (var (c, at) in stops) b.GradientStops.Add(new GradientStop(c, at));
        b.Freeze();
        return b;
    }

    /// Finds the first ancestor of type T in the visual tree (or the element itself).
    public static T? Ancestor<T>(DependencyObject? d) where T : DependencyObject
    {
        while (d is not null)
        {
            if (d is T t) return t;
            d = d is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(d) : LogicalTreeHelper.GetParent(d);
        }
        return null;
    }
}
