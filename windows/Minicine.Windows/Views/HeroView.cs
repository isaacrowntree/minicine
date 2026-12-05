using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Minicine;

namespace MinicineWin;

/// The big banner at the top of Home: backdrop, logo (or title), meta line, overview, Play/Resume + More info.
/// After 4.5 s on the artwork it fades into the title's trailer, muted (Settings.BannerTrailers), while MainWindow
/// says it may (SetTrailerAllowed: nothing else needs the screen), and back to the artwork when it ends.
sealed class HeroView : Grid
{
    public const double TrailerDelay = 4.5;      // seconds of artwork before the trailer (TrailerSettings.bannerDelay on the Mac)
    readonly TrailerView trailer = new() { Cover = true, Opacity = 0, IsHitTestVisible = false };
    readonly Button muteButton;
    readonly DispatcherTimer delay = new() { Interval = TimeSpan.FromSeconds(TrailerDelay) };
    readonly DispatcherTimer reveal = new() { Interval = TimeSpan.FromSeconds(1.4) };
    readonly DispatcherTimer unload = new() { Interval = TimeSpan.FromMilliseconds(850) };
    TextBlock? overview;
    bool allowed, trailerVisible, finished;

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
        Children.Add(trailer);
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

        muteButton = Ui.Button(Ui.Icon(Ui.GMute, 14), "CircleButton", () => SetMuted(!trailer.Muted), "Unmute trailer");
        muteButton.Width = muteButton.Height = 38;
        muteButton.Background = Ui.BlackA(0.45);
        muteButton.HorizontalAlignment = HorizontalAlignment.Right;
        muteButton.VerticalAlignment = VerticalAlignment.Bottom;
        muteButton.Visibility = Visibility.Collapsed;
        System.Windows.Automation.AutomationProperties.SetName(muteButton, "Unmute trailer");
        Children.Add(muteButton);

        delay.Tick += (_, _) => { delay.Stop(); StartTrailer(); };
        reveal.Tick += (_, _) => { reveal.Stop(); ShowTrailer(); };
        unload.Tick += (_, _) => { unload.Stop(); if (!trailerVisible) trailer.Stop(); };
        trailer.State += s =>
        {
            if (s == "playing") { if (!trailerVisible) reveal.Start(); }
            else if (s is "ended" || s.StartsWith("error", StringComparison.Ordinal)) { finished = true; EndTrailer(); }
        };
        Unloaded += (_, _) => StopTrailer();
        Update(title);
    }

    // ---------- trailer ----------

    /// MainWindow's verdict: trailers on, details closed, player idle, window active and not minimised, banner on screen.
    public void SetTrailerAllowed(bool on)
    {
        if (on == allowed) return;
        allowed = on;
        finished = false;
        if (on) Schedule(); else EndTrailer();
    }

    void Schedule()
    {
        delay.Stop();
        if (allowed && !finished && !trailer.IsPlaying && Title.Meta?.Trailers is { Count: > 0 }) delay.Start();
    }

    void StartTrailer()
    {
        if (!allowed || Title.Meta?.Trailers is not { Count: > 0 } ids || !TrailerView.Available) return;
        unload.Stop();
        trailer.Play(ids[0], muted: true, controls: false);
        SetMuted(true);
    }

    void ShowTrailer()
    {
        if (!allowed || !trailer.IsPlaying || trailerVisible) return;
        trailerVisible = true;
        Ui.Fade(trailer, 1, 1400);
        if (overview is not null) Ui.Fade(overview, 0, 600);      // the trailer speaks for itself, like Netflix
        muteButton.Visibility = Visibility.Visible;
        muteButton.Opacity = 0;
        Ui.Fade(muteButton, 1, 600);
    }

    /// Back to the artwork: fade the trailer out, then drop the web view.
    void EndTrailer()
    {
        delay.Stop();
        reveal.Stop();
        if (!trailer.IsPlaying) return;
        trailerVisible = false;
        Ui.Fade(trailer, 0, 800);
        if (overview is not null) Ui.Fade(overview, 1, 600);
        muteButton.Visibility = Visibility.Collapsed;
        unload.Start();
    }

    /// At once, with no fade (the banner is going away).
    public void StopTrailer()
    {
        delay.Stop(); reveal.Stop(); unload.Stop();
        trailerVisible = false;
        trailer.BeginAnimation(OpacityProperty, null);
        trailer.Opacity = 0;
        trailer.Stop();
        muteButton.Visibility = Visibility.Collapsed;
    }

    void SetMuted(bool muted)
    {
        trailer.Muted = muted;
        muteButton.Content = Ui.Icon(muted ? Ui.GMute : Ui.GVolume, 14);
        var tip = muted ? "Unmute trailer" : "Mute trailer";
        muteButton.ToolTip = tip;
        System.Windows.Automation.AutomationProperties.SetName(muteButton, tip);
    }

    public void Layout(double height, double pad)
    {
        Height = height;
        info.Margin = new Thickness(pad, 0, pad, 100);
        info.MaxWidth = 900;
        muteButton.Margin = new Thickness(0, 0, pad, 100);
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
        Schedule();      // the trailer ids may have just arrived with the metadata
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
            if (trailerVisible) ov.Opacity = 0;
            overview = ov;
            info.Children.Add(ov);
        }
        else overview = null;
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
