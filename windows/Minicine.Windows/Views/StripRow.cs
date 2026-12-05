using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace MinicineWin;

/// A Home row: header plus a horizontally scrolling strip of cards, with arrow buttons on hover.
/// Keyboard focus moving along the strip scrolls it smoothly (we handle RequestBringIntoView instead of the instant jump).
sealed class StripRow : StackPanel
{
    readonly MainWindow host;
    readonly TextBlock header = Ui.Text("", 19, FontWeights.SemiBold);
    readonly SmoothScrollViewer scroller = new()
    {
        Strip = true, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
        PanningMode = PanningMode.HorizontalOnly,
    };
    readonly StackPanel items = new() { Orientation = Orientation.Horizontal };
    readonly Button left, right;
    double pad = 28;
    public int RowIndex { get; set; }

    public StripRow(MainWindow host)
    {
        this.host = host;
        Margin = new Thickness(0, 0, 0, 22);
        KeyboardNavigation.SetDirectionalNavigation(this, KeyboardNavigationMode.None);
        Children.Add(header);

        scroller.Content = items;
        var area = new Grid();
        area.Children.Add(scroller);
        left = Arrow(Ui.GLeft, -1);
        left.HorizontalAlignment = HorizontalAlignment.Left;
        right = Arrow(Ui.GRight, +1);
        right.HorizontalAlignment = HorizontalAlignment.Right;
        area.Children.Add(left);
        area.Children.Add(right);
        Children.Add(area);

        items.AddHandler(RequestBringIntoViewEvent, new RequestBringIntoViewEventHandler(OnBringIntoView));
        area.MouseEnter += (_, _) => UpdateArrows();
        area.MouseLeave += (_, _) => UpdateArrows();
        scroller.ScrollChanged += (_, _) => UpdateArrows();
        UpdateArrows();
    }

    Button Arrow(string glyph, int dir)
    {
        var b = Ui.Button(Ui.Icon(glyph, 16), "StripArrow", () => ScrollPage(dir), dir < 0 ? "Scroll left" : "Scroll right");
        b.VerticalAlignment = VerticalAlignment.Top;
        b.Visibility = Visibility.Collapsed;
        return b;
    }

    void ScrollPage(int dir) => scroller.AnimateHorizontal(scroller.HorizontalOffset + dir * Math.Max(200, scroller.ViewportWidth * 0.8));

    void UpdateArrows()
    {
        var over = IsMouseOver;
        left.Visibility = over && scroller.HorizontalOffset > 1 ? Visibility.Visible : Visibility.Collapsed;
        right.Visibility = over && scroller.HorizontalOffset < scroller.ScrollableWidth - 1 ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Layout(string title, double pad, double cardWidth)
    {
        this.pad = pad;
        header.Text = title;
        header.Margin = new Thickness(pad, 0, pad, 0);
        items.Margin = new Thickness(pad, 12, pad, 12);
        var arrowTop = 12 + cardWidth * 9 / 16 / 2 - 20;
        left.Margin = new Thickness(Math.Max(6, pad / 2 - 20), arrowTop, 0, 0);
        right.Margin = new Thickness(0, arrowTop, Math.Max(6, pad / 2 - 20), 0);
    }

    public void Clear() => items.Children.Clear();
    public void Add(CardView card) { card.Margin = new Thickness(0, 0, 12, 0); items.Children.Add(card); }

    void OnBringIntoView(object sender, RequestBringIntoViewEventArgs e)
    {
        if (e.TargetObject is not FrameworkElement fe || !fe.IsDescendantOf(items)) return;
        e.Handled = true;
        var x = fe.TransformToAncestor(items).Transform(new Point(0, 0)).X + items.Margin.Left;
        var w = fe.ActualWidth;
        var off = scroller.HorizontalOffset;
        var view = scroller.ViewportWidth;
        if (x - pad < off) scroller.AnimateHorizontal(x - pad);
        else if (x + w + pad > off + view) scroller.AnimateHorizontal(x + w + pad - view);
        host.EnsureVisible(this, RowIndex);
    }
}
