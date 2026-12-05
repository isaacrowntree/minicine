using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;

namespace MinicineWin;

/// Dark title bar and Mica for a WPF window. Each step is best-effort: older Windows simply ignores it.
static class Chrome
{
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    const int DWMWA_USE_IMMERSIVE_DARK_MODE_OLD = 19;   // Windows 10 1809-1909
    const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;       // Windows 10 20H1+ and 11
    const int DWMWA_SYSTEMBACKDROP_TYPE = 38;           // Windows 11 22H2+ (build 22621)
    const int DWMSBT_MAINWINDOW = 2;                    // Mica

    /// Call from SourceInitialized (the HWND exists, the window isn't shown yet).
    public static void Apply(Window w)
    {
        var hwnd = new WindowInteropHelper(w).Handle;
        if (hwnd == IntPtr.Zero) return;
        try
        {
            // Paint the native background in Minicine's colour so resizing never flashes white.
            if (HwndSource.FromHwnd(hwnd)?.CompositionTarget is { } target) target.BackgroundColor = Ui.BgColor;
        }
        catch { }
        try
        {
            var on = 1;
            if (DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref on, sizeof(int)) != 0)
                DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE_OLD, ref on, sizeof(int));
            // Mica only exists on Windows 11 22H2+; the client area stays Minicine's own solid dark background,
            // so Mica shows in the title bar. On Windows 10 the call is skipped and the bar is plain dark.
            if (Environment.OSVersion.Version.Build >= 22621)
            {
                var mica = DWMSBT_MAINWINDOW;
                DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ref mica, sizeof(int));
            }
        }
        catch { /* dwmapi missing or attribute unsupported: keep the default frame */ }
    }

    /// Brings a window to the front even when another app (the player) has focus.
    public static void BringToFront(Window w)
    {
        if (w.WindowState == WindowState.Minimized) w.WindowState = WindowState.Normal;
        w.Activate();
        // Windows may refuse a background activation; toggling Topmost reliably raises it without keeping it on top.
        w.Topmost = true;
        w.Topmost = false;
        w.Focus();
    }
}
