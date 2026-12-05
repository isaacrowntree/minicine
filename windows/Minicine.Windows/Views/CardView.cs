using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using Minicine;
using Shapes = System.Windows.Shapes;

namespace MinicineWin;

/// One 16:9 tile. Focusable itself; its Play / Details buttons never take focus.
/// Enter plays, Space (or i) opens details, a click on the picture opens details, right-click shows the menu.
sealed class CardView : ContentControl
{
    readonly MainWindow host;
    public Title Title { get; private set; }
    public string Key { get; }
    public int Row { get; set; }
    public int Col { get; set; }
    double width;

    readonly Grid art = new();
    readonly Border shadow = new() { CornerRadius = new CornerRadius(8), Background = Brushes.Black };
    readonly Image image = new() { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock overlayTitle = Ui.Text("", 14, FontWeights.SemiBold);
    readonly ContentControl badges = new() { Focusable = false, IsTabStop = false, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(8) };
    readonly ContentControl tick = new() { Focusable = false, IsTabStop = false, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(8) };
    readonly ContentControl progress = new() { Focusable = false, IsTabStop = false, VerticalAlignment = VerticalAlignment.Bottom };
    readonly Grid actions = new() { Opacity = 0, IsHitTestVisible = false };
    readonly Button playButton;
    readonly TextBlock playLabel = new() { VerticalAlignment = VerticalAlignment.Center };
    readonly Border ring = new() { CornerRadius = new CornerRadius(8), BorderBrush = Ui.Accent, BorderThickness = new Thickness(3), IsHitTestVisible = false, Visibility = Visibility.Collapsed };
    readonly TextBlock leftText = Ui.Text("", 12, color: Ui.Dim);
    readonly TextBlock rightText = Ui.Text("", 12, color: Ui.Dim);
    readonly ScaleTransform scale = new(1, 1);
    readonly RectangleGeometry clip = new() { RadiusX = 8, RadiusY = 8 };
    bool active, pressed;
    string? signature;

    public CardView(MainWindow host, Title title, string key, double width)
    {
        this.host = host;
        Title = title;
        Key = key;
        Focusable = true;
        IsTabStop = true;
        FocusVisualStyle = null;
        Cursor = Cursors.Hand;
        RenderTransform = scale;
        RenderTransformOrigin = new Point(0.5, 0.5);
        KeyboardNavigation.SetDirectionalNavigation(this, KeyboardNavigationMode.None);

        // Picture, darkening gradient, title, badges, tick, hover actions, progress; rounded by a clip.
        art.Children.Add(new Border { Background = Ui.Panel });
        art.Children.Add(image);
        art.Children.Add(new Border
        {
            IsHitTestVisible = false,
            Background = Ui.Gradient(new Point(0, 1), new Point(0, 0.5), (Color.FromArgb(178, 0, 0, 0), 0), (Colors.Transparent, 1)),
        });
        overlayTitle.VerticalAlignment = VerticalAlignment.Bottom;
        overlayTitle.Effect = new DropShadowEffect { BlurRadius = 6, ShadowDepth = 0, Opacity = 0.9, Color = Colors.Black };
        art.Children.Add(overlayTitle);
        art.Children.Add(badges);
        art.Children.Add(tick);

        actions.Children.Add(new Border { Background = Ui.BlackA(0.35) });
        var playContent = new StackPanel { Orientation = Orientation.Horizontal };
        playContent.Children.Add(new TextBlock { Text = Ui.GPlay, FontFamily = Ui.IconFont, FontSize = 11, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 1, 6, 0) });
        playContent.Children.Add(playLabel);
        playButton = Ui.Button(playContent, "CardActionPrimary", () => { Focus(); host.Lib.Play(Title.Item); });
        var detailsButton = Ui.Button(Ui.IconLabel(Ui.GInfo, "Details", 12, 6), "CardActionSecondary", () => { Focus(); host.OpenDetails(Title); });
        detailsButton.Margin = new Thickness(8, 0, 0, 0);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        buttons.Children.Add(playButton);
        buttons.Children.Add(detailsButton);
        actions.Children.Add(buttons);
        art.Children.Add(actions);
        art.Children.Add(progress);
        art.Clip = clip;

        var picture = new Grid();
        picture.Children.Add(shadow);
        picture.Children.Add(art);
        picture.Children.Add(ring);

        var under = new DockPanel { Margin = new Thickness(2, 6, 2, 0), LastChildFill = true };
        DockPanel.SetDock(rightText, Dock.Right);
        rightText.Margin = new Thickness(8, 0, 0, 0);
        under.Children.Add(rightText);
        under.Children.Add(leftText);

        var stack = new StackPanel();
        stack.Children.Add(picture);
        stack.Children.Add(under);
        Content = stack;

        Menus.Attach(this, m => Menus.FillTitle(m, Title, host, withInfo: true));
        MouseEnter += (_, _) => UpdateActive();
        MouseLeave += (_, _) => { pressed = false; UpdateActive(); };
        GotKeyboardFocus += (_, _) => UpdateActive();
        LostKeyboardFocus += (_, _) => UpdateActive();

        Resize(width);
        Update(title);
    }

    public void Resize(double w)
    {
        if (Math.Abs(w - width) < 0.5) return;
        width = w;
        Width = w;
        var h = Math.Round(w * 9 / 16);
        art.Width = w; art.Height = h;
        shadow.Height = h; ring.Height = h;
        clip.Rect = new Rect(0, 0, w, h);
        overlayTitle.MaxWidth = w - 20;
        var t = Title;
        Images.Artwork(image, t.Item, t.Meta, w);
    }

    /// Refreshes everything shown from the (possibly new) Title object for the same id.
    public void Update(Title t)
    {
        Title = t;
        var it = t.Item;
        // Library.Changed fires every second while something plays: skip cards whose look didn't change.
        var sig = $"{it.Id}|{t.Meta?.BackdropPath}|{t.DisplayTitle}|{t.DisplayYear}|{(int)(it.Progress * 200)}|{it.InProgress}|{t.AllWatched}|{t.PlayLabel}|{t.Played is null}|{t.Episodes.Count(e => e.Watched)}|{t.Episodes.Count}";
        if (sig == signature) return;
        signature = sig;
        Images.Artwork(image, it, t.Meta, width);
        overlayTitle.Text = t.DisplayTitle;
        overlayTitle.Margin = new Thickness(10, 0, 10, it.InProgress ? 11 : 9);
        badges.Content = it.Fancy ? Ui.Badges(it, 2, solid: true) : null;
        tick.Content = t.AllWatched ? Ui.WatchedTick() : null;
        progress.Content = it.InProgress ? Ui.Progress(it.Progress) : null;
        playLabel.Text = t.PlayLabel;
        ToolTip = null;
        AutomationNameFor(t);
        UpdateTexts();
    }

    void AutomationNameFor(Title t) => System.Windows.Automation.AutomationProperties.SetName(this, $"{t.DisplayTitle}, {LeftText()}");

    string LeftText()
    {
        var t = Title;
        if (t.Type == TitleType.Show)
        {
            var w = t.Episodes.Count(e => e.Watched);
            return Ui.Plural(t.Episodes.Count, "episode") + (w > 0 && w < t.Episodes.Count ? $" · {w} watched" : "");
        }
        return t.DisplayYear?.ToString() ?? "";
    }

    string RightText()
    {
        var t = Title; var it = t.Item;
        if (t.Type == TitleType.Show) return it.InProgress || t.Played is not null ? it.EpLabel : "";
        return it.InProgress ? Ui.Left(it) : Util.Duration(it.Probe.Duration);
    }

    void UpdateTexts()
    {
        leftText.Text = active ? Title.DisplayTitle : LeftText();
        leftText.Foreground = active ? Ui.White : Ui.Dim;
        rightText.Text = RightText();
    }

    void UpdateActive()
    {
        var now = IsMouseOver || IsKeyboardFocused;
        ring.Visibility = IsKeyboardFocused ? Visibility.Visible : Visibility.Collapsed;
        if (now == active) return;
        active = now;
        Panel.SetZIndex(this, active ? 1 : 0);
        var ease = new QuadraticEase { EasingMode = EasingMode.EaseOut };
        var to = active ? 1.045 : 1.0;
        scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(to, TimeSpan.FromMilliseconds(150)) { EasingFunction = ease });
        scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(to, TimeSpan.FromMilliseconds(150)) { EasingFunction = ease });
        Ui.Fade(actions, active ? 1 : 0, 150);
        actions.IsHitTestVisible = active;
        overlayTitle.Visibility = active ? Visibility.Hidden : Visibility.Visible;
        shadow.Effect = active ? new DropShadowEffect { BlurRadius = 28, ShadowDepth = 6, Direction = 270, Opacity = 0.6, Color = Colors.Black } : null;
        UpdateTexts();
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        if (e.Handled) return;           // a Play / Details button took it
        pressed = true;
        Focus();
        e.Handled = true;
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (!pressed) return;
        pressed = false;
        e.Handled = true;
        host.OpenDetails(Title);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled) return;
        switch (e.Key)
        {
            case System.Windows.Input.Key.Enter: host.Lib.Play(Title.Item); e.Handled = true; break;
            case System.Windows.Input.Key.Space or System.Windows.Input.Key.I: host.OpenDetails(Title); e.Handled = true; break;
        }
    }
}
