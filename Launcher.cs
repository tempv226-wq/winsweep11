using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;

class Program
{
    [STAThread]
    static void Main()
    {
        string runtimeDir = Path.Combine(Path.GetTempPath(), "WinSweep11_Runtime_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(runtimeDir);

        Assembly asm = Assembly.GetExecutingAssembly();
        string[] resources = new[] { "WinSweep11_App.ps1", "WinSweep11_Engine.ps1", "WinSweep11_Updates.ps1", "WinSweep11_Uninstaller.ps1" };
        foreach (string res in resources)
        {
            using (Stream s = asm.GetManifestResourceStream(res))
            {
                if (s == null) continue;
                string outPath = Path.Combine(runtimeDir, res);
                using (FileStream fs = File.Create(outPath))
                {
                    s.CopyTo(fs);
                }
            }
        }

        string fontsDir = Path.Combine(runtimeDir, "fonts");
        Directory.CreateDirectory(fontsDir);
        string[] fontResources = new[] { "GoogleSans-Regular.ttf", "GoogleSans-Medium.ttf", "GoogleSans-Bold.ttf" };
        foreach (string fRes in fontResources)
        {
            using (Stream s = asm.GetManifestResourceStream(fRes))
            {
                if (s == null) continue;
                string outPath = Path.Combine(fontsDir, fRes);
                using (FileStream fs = File.Create(outPath))
                {
                    s.CopyTo(fs);
                }
            }
        }

        string appScript = Path.Combine(runtimeDir, "WinSweep11_App.ps1");
        ProcessStartInfo psi = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + appScript + "\"",
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = runtimeDir
        };

        try
        {
            using (Process p = Process.Start(psi))
            {
                if (p != null) p.WaitForExit();
            }
        }
        finally
        {
            try { Directory.Delete(runtimeDir, true); } catch { }
        }
    }
}
