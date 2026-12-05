using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace MinicineWin;

/// ScrollViewer with eased wheel / programmatic scrolling.
/// Page mode: the wheel scrolls vertically. Strip mode (a horizontal row): Shift+wheel and horizontal wheels scroll it;
/// a plain wheel is left unhandled so it bubbles up and scrolls the page instead of being swallowed.
class SmoothScrollViewer : ScrollViewer
{
    public bool Strip { get; init; }
    double targetH, targetV;
    bool animating;
    readonly Stopwatch clock = new();
    TimeSpan last;

    public SmoothScrollViewer()
    {
        SetResourceReference(StyleProperty, typeof(ScrollViewer));   // use the themed template despite being a subclass
        Focusable = false;
        IsTabStop = false;
        Unloaded += (_, _) => Stop();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        if (e.Handled) return;
        if (Strip)
        {
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) && ScrollableWidth > 0) { ScrollByAnimated(-e.Delta * 2.0, 0); e.Handled = true; }
            return;   // not handled: the page underneath scrolls
        }
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) return;
        ScrollByAnimated(0, -e.Delta * 1.2);
        e.Handled = true;
    }

    /// Horizontal wheel (tilt wheel / precision touchpad), delivered by MainWindow's WM_MOUSEHWHEEL hook.
    public void HorizontalWheel(int delta) => ScrollByAnimated(delta * 1.5, 0);

    protected override void OnScrollChanged(ScrollChangedEventArgs e)
    {
        base.OnScrollChanged(e);
        if (!animating) { targetH = HorizontalOffset; targetV = VerticalOffset; }
    }

    public void ScrollByAnimated(double dx, double dy)
    {
        if (!animating) { targetH = HorizontalOffset; targetV = VerticalOffset; }
        AnimateTo(targetH + dx, targetV + dy);
    }

    public void AnimateTo(double h, double v)
    {
        targetH = Math.Clamp(h, 0, Math.Max(0, ScrollableWidth));
        targetV = Math.Clamp(v, 0, Math.Max(0, ScrollableHeight));
        if (animating) return;
        animating = true;
        clock.Restart();
        last = TimeSpan.Zero;
        CompositionTarget.Rendering += Tick;
    }

    public void AnimateVertical(double v) => AnimateTo(animating ? targetH : HorizontalOffset, v);
    public void AnimateHorizontal(double h) => AnimateTo(h, animating ? targetV : VerticalOffset);

    void Tick(object? sender, EventArgs e)
    {
        var now = clock.Elapsed;
        var dt = Math.Min(0.05, (now - last).TotalSeconds);
        last = now;
        var k = 1 - Math.Exp(-dt * 16);          // ease out, frame-rate independent
        var h = HorizontalOffset + (targetH - HorizontalOffset) * k;
        var v = VerticalOffset + (targetV - VerticalOffset) * k;
        var done = Math.Abs(targetH - h) < 0.6 && Math.Abs(targetV - v) < 0.6;
        ScrollToHorizontalOffset(done ? targetH : h);
        ScrollToVerticalOffset(done ? targetV : v);
        if (done || now > TimeSpan.FromSeconds(2)) Stop();
    }

    public void Stop()
    {
        if (!animating) return;
        animating = false;
        CompositionTarget.Rendering -= Tick;
    }
}
