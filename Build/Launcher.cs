using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("Install-WindowsLanguage")]
[assembly: AssemblyDescription("Windows language installer (GUI)")]
[assembly: AssemblyVersion("0.6.0.0")]
[assembly: AssemblyFileVersion("0.6.0.0")]

// مشغّل EXE للواجهة: يضمّن السكربتين، يكتبهما عند الحاجة، ثم يفتح الواجهة
// دون نافذة كونسول. الملف مستقل تمامًا ويمكن توزيعه وحده.
internal static class Program
{
    private const string FolderName = "WindowsLanguageInstaller";
    private const string GuiName = "Install-WindowsLanguage.Gui.ps1";
    private const string EngineName = "Install-WindowsLanguage.ps1";

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string exeDir = Path.GetDirectoryName(Application.ExecutablePath);
            string root;
            string guiPath;

            // إن وُجد السكربتان بجانب الـ exe نستخدمهما (سلوك portable)،
            // وإلا نستخرج النسخة المضمّنة إلى مجلد بيانات المستخدم.
            if (File.Exists(Path.Combine(exeDir, GuiName)) && File.Exists(Path.Combine(exeDir, EngineName)))
            {
                root = exeDir;
                guiPath = Path.Combine(root, GuiName);
            }
            else
            {
                root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), FolderName);
                Directory.CreateDirectory(root);
                guiPath = Path.Combine(root, GuiName);
                Extract("gui.ps1", guiPath);
                Extract("engine.ps1", Path.Combine(root, EngineName));
            }

            string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(ps)) { ps = "powershell.exe"; }

            StringBuilder argLine = new StringBuilder();
            argLine.Append("-NoProfile -ExecutionPolicy Bypass -STA -File \"").Append(guiPath).Append('"');
            for (int i = 0; i < args.Length; i++)
            {
                argLine.Append(' ').Append(Quote(args[i]));
            }

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = ps;
            psi.Arguments = argLine.ToString();
            psi.WorkingDirectory = root;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;

            // عند تمرير وسائط (مثل -SelfTest) نلتقط المخرج ونحفظه في سجل،
            // لأن النافذة مخفية ولا يوجد كونسول لعرضه.
            bool capture = args.Length > 0;
            psi.RedirectStandardOutput = capture;
            psi.RedirectStandardError = capture;

            StringBuilder outText = new StringBuilder();
            StringBuilder errText = new StringBuilder();

            using (Process p = new Process())
            {
                p.StartInfo = psi;
                if (capture)
                {
                    p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e)
                    {
                        if (e.Data != null) { lock (outText) { outText.AppendLine(e.Data); } }
                    };
                    p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e)
                    {
                        if (e.Data != null) { lock (errText) { errText.AppendLine(e.Data); } }
                    };
                }

                p.Start();
                if (capture)
                {
                    p.BeginOutputReadLine();
                    p.BeginErrorReadLine();
                }
                p.WaitForExit();
                if (capture)
                {
                    p.WaitForExit(); // انتظار تفريغ القراءة غير المتزامنة
                    WriteConsoleLog(root, outText.ToString(), errText.ToString());
                }
                return p.ExitCode;
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "تعذّر تشغيل الواجهة:\n" + ex.Message + "\n\nFailed to start the interface.",
                "Install-WindowsLanguage",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }
    }

    private static void Extract(string resourceName, string targetPath)
    {
        Assembly asm = Assembly.GetExecutingAssembly();
        using (Stream stream = asm.GetManifestResourceStream(resourceName))
        {
            if (stream == null)
            {
                throw new InvalidOperationException("Missing embedded resource: " + resourceName);
            }

            byte[] data = new byte[stream.Length];
            int offset = 0;
            while (offset < data.Length)
            {
                int read = stream.Read(data, offset, data.Length - offset);
                if (read <= 0) { break; }
                offset += read;
            }

            if (File.Exists(targetPath))
            {
                byte[] current = File.ReadAllBytes(targetPath);
                if (current.Length == data.Length && BytesEqual(current, data)) { return; }
            }

            File.WriteAllBytes(targetPath, data);
        }
    }

    private static bool BytesEqual(byte[] a, byte[] b)
    {
        if (a.Length != b.Length) { return false; }
        for (int i = 0; i < a.Length; i++)
        {
            if (a[i] != b[i]) { return false; }
        }
        return true;
    }

    private static void WriteConsoleLog(string root, string outText, string errText)
    {
        try
        {
            string logDir = Path.Combine(root, "Install-WindowsLanguage_Data", "Logs");
            Directory.CreateDirectory(logDir);
            string stamp = DateTime.Now.ToString("yyyyMMdd_HHmmss");

            if (outText.Length > 0)
            {
                File.WriteAllText(Path.Combine(logDir, "GuiConsole_" + stamp + ".out.log"), outText, new UTF8Encoding(false));
            }
            if (errText.Length > 0)
            {
                File.WriteAllText(Path.Combine(logDir, "GuiConsole_" + stamp + ".err.log"), errText, new UTF8Encoding(false));
            }
        }
        catch
        {
            // السجل للتشخيص فقط؛ لا يُفشل التشغيل.
        }
    }

    private static string Quote(string value)
    {
        if (string.IsNullOrEmpty(value)) { return "\"\""; }
        if (value.IndexOfAny(new char[] { ' ', '\t', '"' }) < 0) { return value; }
        return "\"" + value.Replace("\"", "\\\"") + "\"";
    }
}
