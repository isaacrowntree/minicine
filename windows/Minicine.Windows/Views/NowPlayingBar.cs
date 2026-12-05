using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using Minicine;

namespace MinicineWin;

/// Floating remote for whatever mpv is playing: frame, title, seek bar, time, −10 / play-pause / +10 / next / show player / stop.
sealed class NowPlayingBar : Border
{
    readonly Library lib;
    readonly Image frame = new() { Stretch = Stretch.UniformToFill, Width = 96, Height = 54 };
    readonly TextBlock title = Ui.Text("", 14, FontWeights.SemiBold);
    readonly TextBlock time = Ui.Text("", 12, color: Ui.Dim);
    readonly Slider seek = new() { Minimum = 0, Maximum = 1, Margin = new Thickness(0, 4, 0, 0) };
    readonly TextBlock playGlyph = Ui.Icon(Ui.GPause, 16);
    readonly Button playPause, next;
    bool scrubbing;

    public NowPlayingBar(Library lib)
    {
        this.lib = lib;
        Background = new SolidColorBrush(Color.FromArgb(245, 28, 28, 31));
        BorderBrush = Ui.WhiteA(0.1);
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(14);
        Padding = new Thickness(14, 10, 14, 10);
        Effect = new DropShadowEffect { BlurRadius = 30, ShadowDepth = 8, Direction = 270, Opacity = 0.6, Color = Colors.Black };
        HorizontalAlignment = HorizontalAlignment.Center;

        var row = new StackPanel { Orientation = Orientation.Horizontal };
        var pic = new Border { CornerRadius = new CornerRadius(5), Width = 96, Height = 54, Background = Ui.Panel, ClipToBounds = true, Child = frame };
        pic.Clip = new RectangleGeometry(new Rect(0, 0, 96, 54), 5, 5);
        row.Children.Add(pic);

        var middle = new StackPanel { Width = 360, Margin = new Thickness(16, 0, 16, 0), VerticalAlignment = VerticalAlignment.Center };
        var top = new DockPanel();
        DockPanel.SetDock(time, Dock.Right);
        top.Children.Add(time);
        top.Children.Add(Ui.Text("NOW PLAYING", 10, FontWeights.Bold, Ui.Accent));
        middle.Children.Add(top);
        title.Margin = new Thickness(0, 2, 0, 0);
        middle.Children.Add(title);
        middle.Children.Add(seek);
        row.Children.Add(middle);

        // Seek once the mouse is released (click or drag), not on every value change.
        seek.PreviewMouseLeftButtonDown += (_, _) => scrubbing = true;
        seek.PreviewMouseLeftButtonUp += (_, _) => { if (scrubbing) { scrubbing = false; lib.Player.SeekTo(seek.Value); } };
        seek.LostMouseCapture += (_, _) => { if (scrubbing && Mouse.LeftButton == MouseButtonState.Released) { scrubbing = false; lib.Player.SeekTo(seek.Value); } };
        seek.ValueChanged += (_, _) => { if (scrubbing) time.Text = $"{Util.Clock(seek.Value)} / {Util.Clock(lib.Player.Duration)}"; };

        var controls = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        controls.Children.Add(Remote(Ui.Text("−10", 12, FontWeights.SemiBold), "Back 10 seconds", () => lib.Player.Seek(-10)));
        playPause = Remote(playGlyph, "Play / pause", () => lib.Player.TogglePause());
        playPause.Tag = "big";
        playPause.Margin = new Thickness(4, 0, 4, 0);
        controls.Children.Add(playPause);
        controls.Children.Add(Remote(Ui.Text("+10", 12, FontWeights.SemiBold), "Forward 10 seconds", () => lib.Player.Seek(10)));
        next = Remote(Ui.Icon(Ui.GNext, 14), "Next episode", () => lib.Player.PlayNext());
        controls.Children.Add(next);
        controls.Children.Add(new Border { Width = 1, Height = 24, Background = Ui.WhiteA(0.15), Margin = new Thickness(8, 0, 8, 0) });
        controls.Children.Add(Remote(Ui.Icon(Ui.GWindow, 14), "Show player", () => lib.Player.BringForward()));
        controls.Children.Add(Remote(Ui.Icon(Ui.GStop, 14), "Stop and close player", () => lib.Player.Stop()));
        row.Children.Add(controls);
        Child = row;
    }

    static Button Remote(UIElement content, string tip, Action action)
    {
        var b = Ui.Button(content, "RemoteButton", action, tip);
        System.Windows.Automation.AutomationProperties.SetName(b, tip);
        return b;
    }

    public void Refresh()
    {
        var p = lib.Player;
        if (p.Current is not { } it) return;
        Images.Artwork(frame, it, null, 96, preferFrame: true);
        title.Text = it.Kind == Kind.Episode ? $"{it.Title} · {it.EpLabel}" : it.Title;
        playGlyph.Text = p.Paused ? Ui.GPlay : Ui.GPause;
        playPause.ToolTip = p.Paused ? "Play" : "Pause";
        next.Visibility = it.Kind == Kind.Episode && lib.EpisodeAfter(it) is not null ? Visibility.Visible : Visibility.Collapsed;
        if (scrubbing) return;
        seek.Maximum = Math.Max(1, p.Duration);
        seek.Value = Math.Clamp(p.Position, 0, seek.Maximum);
        time.Text = $"{Util.Clock(p.Position)} / {Util.Clock(p.Duration)}";
    }
}
