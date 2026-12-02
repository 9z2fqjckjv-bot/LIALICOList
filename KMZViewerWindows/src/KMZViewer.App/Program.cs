using System.Runtime.InteropServices;
using KMZViewer.Core;

namespace KMZViewer.App;

internal static class Program
{
    private const int AttachParentProcess = -1;

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AttachConsole(int dwProcessId);

    [STAThread]
    private static int Main(string[] args)
    {
        // Optional headless verification mode: KMZViewer.exe --verify <path.kmz>
        int verifyIdx = Array.FindIndex(args, a => a.Equals("--verify", StringComparison.OrdinalIgnoreCase));
        if (verifyIdx >= 0 && verifyIdx + 1 < args.Length)
        {
            AttachConsole(AttachParentProcess);
            string targetFile = args[verifyIdx + 1];
            return VerifyRunner.RunAsync(targetFile, Console.Out, Console.Error).GetAwaiter().GetResult();
        }

        string? initialFile = null;
        foreach (string arg in args)
        {
            if (arg.StartsWith('-'))
            {
                continue;
            }
            string ext = Path.GetExtension(arg).ToLowerInvariant();
            if ((ext == ".kmz" || ext == ".kml") && File.Exists(arg))
            {
                initialFile = Path.GetFullPath(arg);
                break;
            }
        }

        ApplicationConfiguration.Initialize();
        Application.Run(new MainForm(initialFile));
        return 0;
    }
}
