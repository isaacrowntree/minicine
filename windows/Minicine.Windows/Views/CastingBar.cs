using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Threading;
using Minicine;

namespace MinicineWin;

/// Shown while something plays on a TV: which TV, the title, what the TV says it's doing (every second), the note
/// (e.g. pick the audio with the TV remote), and back 10 / pause-play / forward 30 / stop.
sealed class CastingBar : Border
{
    readonly Library lib;
    readonly TextBlock tvName = Ui.Text("", 10, FontWeights.Bold, Ui.Accent);
    readonly TextBlock title = Ui.Text("", 14, FontWeights.SemiBold);
    readonly TextBlock status = Ui.Text("", 12, color: Ui.Dim, wrap: true);
    readonly TextBlock note = Ui.Text("", 12, color: Ui.Dim, wrap: true);
    readonly TextBlock playGlyph = Ui.Icon(Ui.GPause, 16);
    readonly Button back, playPause, forward;
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };

    Casting C => lib.Casting;

    public CastingBar(Library lib)
    {
        this.lib = lib;
        Background = new SolidColorBrush(Color.FromArgb(245, 28, 28, 31));
        BorderBrush = Ui.WhiteA(0.1);
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(14);
        Padding = new Thickness(16, 10, 16, 10);
        Margin = new Thickness(0, 12, 0, 0);
        Effect = new DropShadowEffect { BlurRadius = 30, ShadowDepth = 8, Direction = 270, Opacity = 0.6, Color = Colors.Black };
        HorizontalAlignment = HorizontalAlignment.Center;

        var row = new StackPanel { Orientation = Orientation.Horizontal };
        var icon = Ui.Icon("", 20, Ui.Accent);      // TV
        icon.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(icon);

        var middle = new StackPanel { Width = 380, Margin = new Thickness(14, 0, 14, 0), VerticalAlignment = VerticalAlignment.Center };
        tvName.TextTrimming = TextTrimming.CharacterEllipsis;
        middle.Children.Add(tvName);
        title.Margin = new Thickness(0, 2, 0, 0);
        middle.Children.Add(title);
        status.Margin = new Thickness(0, 2, 0, 0);
        status.MaxHeight = 36;
        middle.Children.Add(status);
        note.Margin = new Thickness(0, 2, 0, 0);
        note.MaxHeight = 36;
        middle.Children.Add(note);
        row.Children.Add(middle);

        var controls = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        back = Remote(Ui.Text("−10", 12, FontWeights.SemiBold), "Back 10 seconds", () => C.Skip(forward: false));
        controls.Children.Add(back);
        playPause = Remote(playGlyph, "Pause or play", () => C.TogglePause());
        playPause.Tag = "big";
        playPause.Margin = new Thickness(4, 0, 4, 0);
        controls.Children.Add(playPause);
        forward = Remote(Ui.Text("+30", 12, FontWeights.SemiBold), "Forward 30 seconds", () => C.Skip(forward: true));
        controls.Children.Add(forward);
        controls.Children.Add(Remote(Ui.Icon(Ui.GStop, 14), "Stop playing on the TV", () => C.Stop()));
        row.Children.Add(controls);
        Child = row;

        timer.Tick += (_, _) => { if (C.Current is null) timer.Stop(); else status.Text = C.StatusLine(); };
        Unloaded += (_, _) => timer.Stop();
    }

    static Button Remote(UIElement content, string tip, Action action)
    {
        var b = Ui.Button(content, "RemoteButton", action, tip);
        System.Windows.Automation.AutomationProperties.SetName(b, tip);
        return b;
    }

    /// Called on Library.Changed. Returns whether there is anything to show.
    public bool Refresh()
    {
        if (C.Current is not { } s) { timer.Stop(); return false; }
        tvName.Text = "ON " + s.Tv.Name.ToUpperInvariant();
        title.Text = s.Title;
        status.Text = C.StatusLine();
        note.Text = s.Note ?? "";
        note.Visibility = s.Note is null ? Visibility.Collapsed : Visibility.Visible;
        var skip = C.CanSkip ? Visibility.Visible : Visibility.Collapsed;
        back.Visibility = forward.Visibility = skip;
        playPause.Visibility = C.Started ? Visibility.Visible : Visibility.Collapsed;
        var paused = C.Status?.State == "PAUSED_PLAYBACK";
        playGlyph.Text = paused ? Ui.GPlay : Ui.GPause;
        playPause.ToolTip = paused ? "Play" : "Pause";
        if (!timer.IsEnabled) timer.Start();
        return true;
    }
}
