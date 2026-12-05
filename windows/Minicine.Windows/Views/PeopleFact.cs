using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using Minicine;

namespace MinicineWin;

/// "Cast" / "Director" / "Writers" on the details panel: names that each show a card (photo, what they're known for,
/// an IMDb link) when hovered. Mirrors macos/Sources/Minicine/People.swift.
sealed class PeopleFact : StackPanel
{
    public PeopleFact(string label, IReadOnlyList<string> names)
    {
        Margin = new Thickness(0, 0, 0, 11);
        Children.Add(Ui.Text(label, 12, color: Ui.Dim));
        var flow = new WrapPanel { Margin = new Thickness(0, 2, 0, 0) };
        for (var i = 0; i < names.Count; i++)
        {
            var name = new PersonName(names[i]);
            if (i < names.Count - 1)
            {
                var p = new StackPanel { Orientation = Orientation.Horizontal };
                p.Children.Add(name);
                p.Children.Add(new TextBlock { Text = ", ", FontSize = 13.5, Foreground = Ui.WhiteA(0.92) });
                flow.Children.Add(p);
            }
            else flow.Children.Add(name);
        }
        Children.Add(flow);
    }
}

/// One name. Opens its card after a short hover; the card stays open while the pointer is on the name or the card, so
/// its link can be clicked, and closes shortly after it leaves both.
sealed class PersonName : TextBlock
{
    readonly string name;
    readonly Popup popup;
    readonly Border card = new()
    {
        Background = new SolidColorBrush(Color.FromRgb(0x1E, 0x1E, 0x23)), CornerRadius = new CornerRadius(12), BorderBrush = Ui.WhiteA(0.1),
        BorderThickness = new Thickness(1), Padding = new Thickness(14), Margin = new Thickness(16, 4, 16, 20), Height = 156,
        Effect = new DropShadowEffect { BlurRadius = 20, ShadowDepth = 6, Direction = 270, Opacity = 0.6, Color = Colors.Black },
    };
    readonly System.Windows.Threading.DispatcherTimer timer = new();
    bool overCard;

    public PersonName(string name)
    {
        this.name = name;
        Text = name;
        FontSize = 13.5;
        Foreground = Ui.WhiteA(0.92);
        Cursor = Cursors.Hand;
        popup = new Popup
        {
            PlacementTarget = this, Placement = PlacementMode.Bottom, AllowsTransparency = true, StaysOpen = true,
            PopupAnimation = PopupAnimation.Fade, Child = card, HorizontalOffset = -16,
        };
        card.MouseEnter += (_, _) => { overCard = true; Update(); };
        card.MouseLeave += (_, _) => { overCard = false; Update(); };
        timer.Tick += (_, _) => { timer.Stop(); popup.IsOpen = IsMouseOver || overCard; };
        MouseEnter += (_, _) =>
        {
            TextDecorations = System.Windows.TextDecorations.Underline;
            Update();
            if (People.Shared.Get(name) is null) _ = Load();
        };
        MouseLeave += (_, _) => { TextDecorations = null; Update(); };
        // A click opens the card at once (and touch has no hover).
        MouseLeftButtonUp += (_, e) => { e.Handled = true; Fill(); popup.IsOpen = true; };
        // Popups float above other apps: close it when Minicine goes to the background.
        void Deactivated(object? s, EventArgs e) { timer.Stop(); popup.IsOpen = false; }
        Window? window = null;
        Loaded += (_, _) => { window = Window.GetWindow(this); if (window is not null) window.Deactivated += Deactivated; };
        Unloaded += (_, _) =>
        {
            timer.Stop();
            popup.IsOpen = false;
            if (window is not null) window.Deactivated -= Deactivated;
        };
    }

    void Update()
    {
        var want = IsMouseOver || overCard;
        timer.Stop();
        if (want == popup.IsOpen) return;
        if (want) Fill();
        timer.Interval = TimeSpan.FromMilliseconds(want ? 350 : 250);
        timer.Start();
    }

    async Task Load()
    {
        await People.Shared.LoadAsync(name);
        Fill();
    }

    void Fill()
    {
        var person = People.Shared.Get(name);
        var row = new StackPanel { Orientation = Orientation.Horizontal };

        var photo = new Grid { Width = 96, Height = 128, Clip = new RectangleGeometry(new Rect(0, 0, 96, 128), 8, 8) };
        photo.Children.Add(new Border { Background = Ui.WhiteA(0.06) });
        if (person?.PhotoPath is { } path && System.IO.File.Exists(path))
        {
            var img = new Image { Stretch = Stretch.UniformToFill, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            Images.Show(img, "person:" + path, () => Task.FromResult<string?>(path), Images.PixelsFor(96));
            photo.Children.Add(img);
        }
        else
        {
            var glyph = person is null ? Ui.Text("…", 18, color: Ui.Dim) : (TextBlock)Ui.Icon(Ui.GPerson, 30, Ui.Dim);
            glyph.HorizontalAlignment = HorizontalAlignment.Center;
            glyph.VerticalAlignment = VerticalAlignment.Center;
            photo.Children.Add(glyph);
        }
        row.Children.Add(photo);

        var text = new DockPanel { Width = 190, Margin = new Thickness(14, 0, 0, 0), LastChildFill = false };
        var top = new StackPanel();
        top.Children.Add(Ui.Text(name, 15, FontWeights.SemiBold, wrap: true));
        if (person?.KnownFor is { Length: > 0 } k)
        {
            var known = Ui.Text(k, 12.5, color: Ui.Dim, maxLines: 4);
            known.Margin = new Thickness(0, 6, 0, 0);
            top.Children.Add(known);
        }
        DockPanel.SetDock(top, Dock.Top);
        text.Children.Add(top);
        if (person?.Url is { } url)
        {
            var link = Ui.ImdbLink("Open on IMDb", url, 12.5);
            link.HorizontalAlignment = HorizontalAlignment.Left;
            DockPanel.SetDock(link, Dock.Bottom);
            text.Children.Add(link);
        }
        row.Children.Add(text);
        card.Child = row;
    }
}
