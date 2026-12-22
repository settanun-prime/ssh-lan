// hands for buttons.ps1: presses a button the way assistive software does (a hidden or greyed-out one refuses), and answers the
// Windows dialogs the app opens. The dialogs are the real ones; only the person is missing
using System; using System.Collections.Generic; using System.Linq; using System.Runtime.InteropServices; using System.Text; using System.Threading;
using System.Windows.Automation.Peers; using System.Windows.Automation.Provider; using System.Windows.Controls;
public static class Press {
    public static void Button(System.Windows.Controls.Button b) { ((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke(); }
}
public static class Answer {
    delegate bool Each(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(Each f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr p, Each f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, string l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, StringBuilder l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr h);
    const uint WM_SETTEXT = 0x0C, WM_GETTEXT = 0x0D, WM_COMMAND = 0x111, BM_CLICK = 0xF5, BFFM_SETSELECTIONW = 0x467, WM_CHAR = 0x102, EM_SETSEL = 0xB1;
    public static volatile bool Yes = true;      // how the next question is answered
    public static volatile string Text = "";     // the path or number typed into the next dialog that asks for one
    static readonly List<string> seen = new List<string>();
    public static string[] TakeSeen() { lock (seen) { var a = seen.ToArray(); seen.Clear(); return a; } }
    static string Class(IntPtr h) { var s = new StringBuilder(200); GetClassName(h, s, 200); return s.ToString(); }
    static string Read(IntPtr h) { var s = new StringBuilder(4000); SendMessage(h, WM_GETTEXT, (IntPtr)4000, s); return s.ToString(); }
    static void Hit(IntPtr button) { PostMessage(button, BM_CLICK, IntPtr.Zero, IntPtr.Zero); }
    // a dialog of this program is on the screen
    public static bool Open() { uint me = (uint)System.Diagnostics.Process.GetCurrentProcess().Id; bool any = false; EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); if (p == me && IsWindowVisible(h) && Class(h) == "#32770") any = true; return true; }, IntPtr.Zero); return any; }
    public static void Start() {
        uint me = (uint)System.Diagnostics.Process.GetCurrentProcess().Id; var done = new Dictionary<IntPtr, DateTime>();
        var t = new Thread(() => { while (true) { Thread.Sleep(150); try {
            var tops = new List<IntPtr>();
            EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); if (p == me && IsWindowVisible(h) && IsWindowEnabled(h)) { var c = Class(h); if (c == "#32770" || c.StartsWith("WindowsForms10.Window")) tops.Add(h); } return true; }, IntPtr.Zero);
            foreach (var h in tops) {
                DateTime at; if (done.TryGetValue(h, out at) && (DateTime.UtcNow - at).TotalSeconds < 4) continue;
                var kids = new List<IntPtr>(); EnumChildWindows(h, (k, l) => { kids.Add(k); return true; }, IntPtr.Zero);
                var cls = kids.ToDictionary(k => k, Class);
                var buttons = kids.Where(k => cls[k].IndexOf("BUTTON", StringComparison.OrdinalIgnoreCase) >= 0 && IsWindowVisible(k)).ToArray();
                if (buttons.Length == 0) continue;
                var words = string.Join(" ", kids.Where(k => cls[k].IndexOf("STATIC", StringComparison.OrdinalIgnoreCase) >= 0).Select(Read).Where(x => x.Trim().Length > 0).ToArray());
                IntPtr yes = buttons.FirstOrDefault(b => GetDlgCtrlID(b) == 6), no = buttons.FirstOrDefault(b => GetDlgCtrlID(b) == 7), ok = buttons.FirstOrDefault(b => GetDlgCtrlID(b) == 1), cancel = buttons.FirstOrDefault(b => GetDlgCtrlID(b) == 2);
                if (!Class(h).StartsWith("#")) ok = buttons.FirstOrDefault(b => Read(b).Replace("&", "") == "OK");
                bool file = cls.Values.Any(c => c == "DUIViewWndClassName"), tree = cls.Values.Any(c => c == "SysTreeView32");
                string kind;
                if (yes != IntPtr.Zero) { kind = "question"; Hit(Yes ? yes : no); }
                else if (file) {
                    // the box for the name comes a moment after the window. Typed letter by letter: text put in all at once is not noticed
                    kind = "file"; IntPtr edit = IntPtr.Zero;
                    for (int i = 0; i < 40 && edit == IntPtr.Zero; i++) { Thread.Sleep(100); EnumChildWindows(h, (k, l) => { int id = GetDlgCtrlID(k); if ((id == 1001 || id == 1148) && Class(k) == "Edit" && IsWindowVisible(k)) edit = k; return true; }, IntPtr.Zero); }
                    Thread.Sleep(500);
                    if (Text.Length == 0 || edit == IntPtr.Zero) Hit(cancel);
                    else { SendMessage(edit, EM_SETSEL, IntPtr.Zero, (IntPtr)(-1)); foreach (char c in Text) SendMessage(edit, WM_CHAR, (IntPtr)c, IntPtr.Zero); Thread.Sleep(400); words += " typed: " + Read(edit); Hit(ok); }
                }
                else if (tree) { kind = "folder"; Thread.Sleep(700); if (Text.Length == 0) Hit(cancel); else { SendMessage(h, BFFM_SETSELECTIONW, (IntPtr)1, Text); Thread.Sleep(700); Hit(ok); } }
                else {
                    var edit = kids.FirstOrDefault(k => cls[k].IndexOf("EDIT", StringComparison.OrdinalIgnoreCase) >= 0 && IsWindowVisible(k));
                    if (edit != IntPtr.Zero) { kind = "number"; SendMessage(edit, WM_SETTEXT, IntPtr.Zero, Text); Thread.Sleep(200); Hit(ok); }
                    else { kind = "message"; Hit(buttons[0]); }
                }
                done[h] = DateTime.UtcNow; lock (seen) seen.Add(kind + ": " + words.Replace("\r", " ").Replace("\n", " "));
            } } catch (Exception e) { lock (seen) seen.Add("answerer: " + e.Message); } } });
        t.IsBackground = true; t.Start();
    }
}
// says where the window's own thread is when it has not answered for a minute and a half, and ends the test after four: a window that
// never comes back is the worst thing a button can do, and it must not look like a slow machine
public static class Guard {
    public static void Start(System.Windows.Threading.Dispatcher ui, System.Management.Automation.Runspaces.Runspace rs) {
        long beat = DateTime.UtcNow.Ticks;
        var t = new Thread(() => { bool told = false; while (!ui.HasShutdownStarted) {
            ui.BeginInvoke(System.Windows.Threading.DispatcherPriority.Send, (Action)(() => Interlocked.Exchange(ref beat, DateTime.UtcNow.Ticks)));
            Thread.Sleep(5000);
            double silent = TimeSpan.FromTicks(DateTime.UtcNow.Ticks - Interlocked.Read(ref beat)).TotalSeconds;
            if (silent < 90) { told = false; continue; }
            if (!told) { told = true; string at; try { at = string.Join(" < ", rs.Debugger.GetCallStack().Select(f => f.FunctionName + " " + System.IO.Path.GetFileName(f.ScriptName ?? "") + ":" + f.ScriptLineNumber).ToArray()); } catch (Exception e) { at = e.Message; } Console.WriteLine("FAILED | the window has not answered for " + (int)silent + " s, it is at: " + at); }
            if (silent > 240) { Console.WriteLine("FAILED | the window never came back"); Console.Out.Flush(); Environment.Exit(3); }
        } });
        t.IsBackground = true; t.Start();
    }
}
