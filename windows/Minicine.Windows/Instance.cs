using System.IO;
using System.IO.Pipes;
using System.Text;
using Microsoft.Win32;
using Minicine;

namespace MinicineWin;

/// One Minicine per data folder. A second launch (a minicine:// link, or just opening Minicine again) hands its link to the running
/// one over a named pipe and exits; the running one handles the link or comes to the front. Also registers the minicine://
/// scheme for this user (HKCU\Software\Classes\minicine), pointing at this Minicine.exe.
static class Instance
{
    static Mutex? mutex;
    // Per data folder, so a test copy with MINICINE_DATA runs beside the real one.
    static readonly string Id = Util.Md5(Paths.Data.ToLowerInvariant())[..12];
    static string PipeName => $"minicine-app-{Id}";

    /// True when this is the only Minicine running (for this data folder).
    public static bool Claim()
    {
        mutex = new Mutex(true, $"Local\\Minicine-{Id}", out var created);
        return created;
    }

    /// The minicine:// link among the arguments, if any.
    public static string? LinkIn(IEnumerable<string> args) => args.FirstOrDefault(a => a.StartsWith("minicine:", StringComparison.OrdinalIgnoreCase));

    /// Sends a link (or "" to just bring Minicine forward) to the running Minicine.
    public static void Forward(string? link)
    {
        try
        {
            using var c = new NamedPipeClientStream(".", PipeName, PipeDirection.Out, PipeOptions.CurrentUserOnly);
            c.Connect(3000);
            using var w = new StreamWriter(c, new UTF8Encoding(false));
            w.WriteLine(link ?? "");
            w.Flush();
        }
        catch (Exception e) { App.Log(e); }
    }

    /// Listens for later launches; `received` runs on the thread pool with the link ("" = just come forward).
    public static void Listen(Action<string> received) => _ = Task.Run(async () =>
    {
        while (true)
        {
            try
            {
                using var server = new NamedPipeServerStream(PipeName, PipeDirection.In, 1, PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await server.WaitForConnectionAsync();
                using var r = new StreamReader(server, Encoding.UTF8);
                var line = await r.ReadLineAsync() ?? "";
                if (line.Length > 4096) continue;
                received(line.Trim());
            }
            catch (Exception e) { App.Log(e); await Task.Delay(1000); }
        }
    });

    /// minicine:// opens this Minicine.exe. Rewritten only when it points somewhere else (the app was moved).
    public static void RegisterScheme()
    {
        try
        {
            if (Environment.ProcessPath is not { } exe) return;
            var command = $"\"{exe}\" \"%1\"";
            using var key = Registry.CurrentUser.CreateSubKey(@"Software\Classes\minicine");
            using var cmd = key.CreateSubKey(@"shell\open\command");
            if (cmd.GetValue("") as string == command) return;
            key.SetValue("", "URL:Minicine");
            key.SetValue("URL Protocol", "");
            using (var icon = key.CreateSubKey("DefaultIcon")) icon.SetValue("", $"\"{exe}\",0");
            cmd.SetValue("", command);
        }
        catch (Exception e) { App.Log(e); }
    }
}
