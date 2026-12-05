using System.IO;
using System.Windows;
using System.Windows.Threading;
using Minicine;

namespace MinicineWin;

public partial class App : Application
{
    static readonly string LogFile = Path.Combine(Paths.Data, "error.log");

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        DispatcherUnhandledException += OnUiException;
        AppDomain.CurrentDomain.UnhandledException += (_, a) => Log(a.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, a) => { Log(a.Exception); a.SetObserved(); };

        // Library captures SynchronizationContext.Current so its Changed event lands on this (UI) thread.
        if (SynchronizationContext.Current is not DispatcherSynchronizationContext)
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(Dispatcher));

        // Already running: hand it the link (or just bring it forward) and leave.
        var link = Instance.LinkIn(e.Args);
        if (!Instance.Claim())
        {
            Instance.Forward(link);
            Shutdown();
            return;
        }
        Instance.RegisterScheme();

        var window = new MainWindow();
        MainWindow = window;
        Instance.Listen(l => Dispatcher.InvokeAsync(async () =>
        {
            if (l.Length == 0) Chrome.BringToFront(window);
            else await window.HandleLink(l);
        }));
        window.Show();
        if (link is not null) _ = window.HandleLink(link);
    }

    void OnUiException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        // Keep Minicine running: log it and tell the user once, rather than vanishing.
        Log(e.Exception);
        e.Handled = true;
        (MainWindow as global::MinicineWin.MainWindow)?.ShowError("Something went wrong. Details are in " + LogFile);
    }

    public static void Log(Exception? ex)
    {
        if (ex is null) return;
        try { File.AppendAllText(LogFile, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {ex}\n\n"); } catch { }
    }
}
